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
    private var hovering = false {
        didSet {
            guard hovering != oldValue else { return }
            ToolMotion.AppKitPreset.applySurfaceTransition(to: layer, reduceMotion: !isEnabled)
            needsDisplay = true
        }
    }

    init(workspace: JSONFormatterToolWorkspaceModel, didChange: @escaping () -> Void) {
        self.workspace = workspace
        self.didChange = didChange
        keys = [\.escape, \.unescape, \.sortKeys]
        super.init(frame: .zero, pullsDown: true)
        isBordered = false
        focusRingType = .exterior
        wantsLayer = true
        font = ToolFonts.buttonSmall
        contentTintColor = ToolPalette.textPrimary
        (cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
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
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .inVisibleRect, .activeInKeyWindow],
                                       owner: self, userInfo: nil))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
                     xRadius: ToolMetrics.CornerRadius.control, yRadius: ToolMetrics.CornerRadius.control).fill()
    }
    override func mouseEntered(with event: NSEvent) { hovering = isEnabled }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override var intrinsicContentSize: NSSize {
        let text = item(at: 0)?.title ?? "处理选项"
        let width = ceil((text as NSString).size(withAttributes: [.font: font ?? ToolFonts.buttonSmall]).width)
        return NSSize(width: max(84, width + 32), height: ToolMetrics.ControlHeight.compact28)
    }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds, xRadius: ToolMetrics.CornerRadius.control,
                                 yRadius: ToolMetrics.CornerRadius.control)
        ((isHighlighted || hovering) && isEnabled ? ToolPalette.activeFill : ToolPalette.utilityBackground).setFill()
        shape.fill()
        let title = item(at: 0)?.title ?? "处理选项"
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font ?? ToolFonts.buttonSmall, .foregroundColor: isEnabled ? ToolPalette.textPrimary : ToolPalette.textTertiary
        ]
        let size = (title as NSString).size(withAttributes: attributes)
        (title as NSString).draw(at: NSPoint(x: 10, y: (bounds.height - size.height) / 2), withAttributes: attributes)
        let config = NSImage.SymbolConfiguration(pointSize: ToolMetrics.IconSize.micro, weight: .semibold)
            .applying(.init(paletteColors: [ToolPalette.textSecondary]))
        NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)?.withSymbolConfiguration(config)?
            .draw(in: NSRect(x: bounds.width - 18, y: bounds.midY - 3.5, width: 10, height: 7),
                  from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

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
