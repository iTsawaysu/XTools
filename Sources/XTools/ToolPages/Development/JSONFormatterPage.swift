import XToolsCore
import AppKit
import Combine

@MainActor
final class JSONFormatterToolWorkspaceModel: ObservableObject {
    static let key = ToolWorkspaceKey<JSONFormatterToolWorkspaceModel>(toolID: FormatterHubWorkspaceModel.toolID, slot: "json") { preferences in
        JSONFormatterToolWorkspaceModel(preferences: preferences)
    }

    @Published var input = "" {
        didSet {
            guard !ExactUTF8Identity.isExactlyEqual(input, oldValue) else { return }
            execution.sourceDidChange()
        }
    }
    @Published var escape: Bool = false {
        didSet {
            guard escape != oldValue else { return }
            execution.sourceDidChange()
            if escape && unescape { unescape = false }
            preferences.set(escape, for: TextDevelopmentToolPreferenceKeys.jsonEscape)
        }
    }
    @Published var unescape: Bool = false {
        didSet {
            guard unescape != oldValue else { return }
            execution.sourceDidChange()
            if unescape && escape { escape = false }
            preferences.set(unescape, for: TextDevelopmentToolPreferenceKeys.jsonUnescape)
        }
    }
    @Published var formatMode: FormatterIndentMode {
        didSet {
            guard formatMode != oldValue else { return }
            execution.sourceDidChange()
            preferences.set(formatMode, for: TextDevelopmentToolPreferenceKeys.jsonIndent)
        }
    }
    @Published var sortKeys: Bool = false {
        didSet {
            guard sortKeys != oldValue else { return }
            execution.sourceDidChange()
            preferences.set(sortKeys, for: TextDevelopmentToolPreferenceKeys.jsonSortKeys)
        }
    }

    let execution = IndexFormatExecutionSession()
    private let preferences: ToolPreferenceStore

    var output: String { execution.binding.output }
    var error: String? { execution.binding.error }
    var warning: String? { execution.binding.warning }

    init(preferences: ToolPreferenceStore) {
        self.preferences = preferences
        formatMode = preferences.value(for: TextDevelopmentToolPreferenceKeys.jsonIndent)
        unescape = preferences.value(for: TextDevelopmentToolPreferenceKeys.jsonUnescape)
        escape = preferences.value(for: TextDevelopmentToolPreferenceKeys.jsonEscape)
        sortKeys = preferences.value(for: TextDevelopmentToolPreferenceKeys.jsonSortKeys)
    }

    func clear() {
        execution.invalidate()
        input = ""
    }

    func makeWorkbench(owner: ToolPageController) -> IndexFormatWorkbench {
        let indent = NumberConversionOptions(indentLabel: "缩进") { [self] mode in
            formatMode = mode
            if !execution.binding.output.isEmpty { format() }
        }
        let options = JSONFormatOptions(workspace: self) { [self] in
            if !execution.binding.output.isEmpty { format() }
        }
        let bench = IndexFormatWorkbench(
            owner: owner,
            inputPlaceholder: #"{"name":"XTools","tags":["dev","macos"]}"#,
            leadingControls: [indent, options],
            onEdit: { self.input = $0 }, onFormat: format, onClear: clear
        )
        bench.bind(execution) { [self] workbench in
            indent.select(formatMode.id, reduceMotion: workbench.reduceMotion)
            options.refresh()
            workbench.display(input: input, execution: execution, syntax: .json)
        }
        return bench
    }

    private struct Snapshot: Sendable {
        let input: String
        let mode: FormatterIndentMode
        let sortKeys: Bool
        let unescape: Bool
        let escape: Bool
    }

    private func format() {
        guard !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            execution.invalidate()
            return
        }

        let snapshot = Snapshot(
            input: input,
            mode: formatMode,
            sortKeys: sortKeys,
            unescape: unescape,
            escape: escape
        )
        execution.schedule(snapshot: snapshot, sourceText: snapshot.unescape ? nil : snapshot.input, delay: .zero, cooperativeCancellation: true) { snapshot in
            return FormatRunner.run(snapshot.input) { raw -> JSONFormatting.FormattingResult in
                let value = snapshot.unescape ? try JSONFormatting.unescapeJSONChecked(raw) : raw
                // Unescaping may produce empty/whitespace text. Preserve the
                // original quiet-empty behavior after this transformation.
                guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    return JSONFormatting.FormattingResult(text: "")
                }
                let formattedResult: JSONFormatting.FormattingResult
                switch snapshot.mode {
                case .two:
                    formattedResult = try JSONFormatting.formatResult(
                        value,
                        sortKeys: snapshot.sortKeys,
                        indentWidth: 2
                    )
                case .four:
                    formattedResult = try JSONFormatting.formatResult(
                        value,
                        sortKeys: snapshot.sortKeys,
                        indentWidth: 4
                    )
                case .compact:
                    formattedResult = try JSONFormatting.minifyResult(
                        value,
                        sortKeys: snapshot.sortKeys
                    )
                }

                if snapshot.escape {
                    let escaped = try JSONFormatting.escapeJSONChecked(formattedResult.text)
                    return JSONFormatting.FormattingResult(
                        text: escaped,
                        warning: formattedResult.warning,
                        duplicateKeys: formattedResult.duplicateKeys
                    )
                }
                return formattedResult
            }
            .binding(text: { $0.text }, warning: { $0.warning })
        }
    }
}

/// 选项可独立勾选，转义与去转义的互斥及偏好持久化由工作区统一处理。
private final class JSONFormatOptions: NSPopUpButton {
    private let workspace: JSONFormatterToolWorkspaceModel
    private let didChange: () -> Void
    private let keys: [ReferenceWritableKeyPath<JSONFormatterToolWorkspaceModel, Bool>]

    init(workspace: JSONFormatterToolWorkspaceModel, didChange: @escaping () -> Void) {
        self.workspace = workspace
        self.didChange = didChange
        keys = [\.escape, \.unescape, \.sortKeys]
        super.init(frame: .zero, pullsDown: true)
        font = ToolFonts.groupHeader
        setAccessibilityLabel("处理选项")
        addItem(withTitle: "处理选项")
        let items = [("转义", "转义为字符串"), ("去转义", "去除转义"), ("Key 排序", "按字典序排序所有键")]
        for (index, element) in items.enumerated() {
            if index == 2 { menu?.addItem(.separator()) }
            let item = NSMenuItem(title: element.0, action: #selector(toggle(_:)), keyEquivalent: "")
            item.target = self
            item.toolTip = element.1
            item.tag = index
            menu?.addItem(item)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func refresh() {
        for item in itemArray.dropFirst() where !item.isSeparatorItem {
            item.state = workspace[keyPath: keys[item.tag]] ? .on : .off
        }
    }

    @objc private func toggle(_ item: NSMenuItem) {
        guard isEnabled, window != nil, !isHiddenOrHasHiddenAncestor else { return }
        workspace[keyPath: keys[item.tag]].toggle()
        refresh()
        didChange()
    }
}
