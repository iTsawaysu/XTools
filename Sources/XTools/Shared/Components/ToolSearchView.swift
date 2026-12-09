import AppKit
import XToolsCore

final class ToolSearchView: ToolSurface, NSTextFieldDelegate {
    let field = IndexCaretTextField(frame: .zero)
    private let glass = NSImageView()
    private let box = ToolSurface()
    private let clear: ToolActionButton
    private let onChange: (String) -> Void

    init(_ placeholder: String, clearTitle: String, onChange: @escaping (String) -> Void) {
        self.onChange = onChange
        clear = ToolActionButton(clearTitle, symbol: IndexActionSymbol.searchClear, style: .icon) { [weak field] in
            onChange("")
            if let field { field.window?.makeFirstResponder(field) }
        }
        super.init(frame: .zero)
        box.stroke = ToolPalette.border
        box.fill = ToolPalette.editorBackground
        box.radius = ToolMetrics.CornerRadius.field
        glass.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)
        glass.symbolConfiguration = .init(pointSize: ToolMetrics.IconSize.small, weight: .medium)
        glass.contentTintColor = ToolPalette.textSecondary
        glass.setAccessibilityElement(false)
        AppKitTextEditingConfiguration.applyBorderlessBodyStyle(
            field, placeholder: placeholder, alignment: .left,
            contentInsets: .init(leading: 32, trailing: 40)
        )
        field.delegate = self
        field.setAccessibilityLabel(placeholder)
        addSubview(box)
        box.addSubview(glass)
        box.addSubview(field)
        box.addSubview(clear)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func setFocused(_ focused: Bool) {
        box.stroke = focused ? ToolPalette.focusRing : ToolPalette.border
        box.strokeWidth = focused ? 1.5 : 0.5
        if focused { AppKitTextEditingConfiguration.configureCurrentFieldEditor(for: field) }
    }

    func controlTextDidBeginEditing(_ obj: Notification) { setFocused(true) }
    func controlTextDidEndEditing(_ obj: Notification) { setFocused(false) }

    func controlTextDidChange(_ obj: Notification) {
        AppKitTextEditingConfiguration.configureCurrentFieldEditor(for: field)
        if field.isEditable { onChange(field.stringValue) }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.insertNewline(_:)) else { return false }
        control.window?.makeFirstResponder(nil)
        return true
    }

    func display(_ query: String) {
        clear.isHidden = query.isEmpty
        guard !ExactUTF8Identity.isExactlyEqual(query, field.stringValue),
              (field.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
        field.setStringFromExternalBinding(query)
    }

    override func layout() {
        super.layout()
        box.frame = CGRect(x: 2, y: 1, width: min(320, max(0, bounds.width - 4)), height: ToolMetrics.ControlHeight.field38)
        field.frame = box.bounds
        glass.frame = CGRect(x: 11, y: 12, width: 14, height: 14)
        clear.frame = CGRect(x: box.bounds.width - 28, y: 7, width: 24, height: 24)
    }
}
