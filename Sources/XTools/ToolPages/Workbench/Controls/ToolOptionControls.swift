import AppKit
import XToolsCore

/// 选项栏的短输入沿用工作台的字段编辑器。失焦或回车才确认数字，组合输入期间不改写文本。
class ToolOptionInput: ToolSurface, NSTextFieldDelegate {
    let field = IndexCaretTextField(frame: .zero)
    private let width: CGFloat
    private let flat: Bool
    var onEdit: ((String) -> Void)?

    init(placeholder: String, fieldWidth: CGFloat, embedsFlat: Bool,
         alignment: NSTextAlignment = .left) {
        width = fieldWidth
        flat = embedsFlat
        super.init(frame: .zero)
        radius = ToolMetrics.CornerRadius.field
        fill = flat ? .clear : ToolPalette.editorBackground
        stroke = flat ? .clear : ToolPalette.border
        AppKitTextEditingConfiguration.applyBorderlessBodyStyle(
            field, placeholder: placeholder, alignment: alignment, contentInsets: .init(leading: 4, trailing: 4)
        )
        field.delegate = self
        field.setAccessibilityLabel(placeholder)
        addSubview(field)
        setLive(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        NSSize(width: width, height: ToolMetrics.ControlHeight.compact28)
    }

    override func layout() {
        super.layout()
        field.frame = bounds
    }

    func setLive(_ live: Bool) {
        if !live, let editor = field.currentEditor(), field.window?.firstResponder === editor {
            field.window?.makeFirstResponder(nil)
        }
        field.isEditable = live
        field.isSelectable = live
    }

    func display(_ text: String) {
        guard (field.currentEditor() as? NSTextView)?.hasMarkedText() != true,
              !ExactUTF8Identity.isExactlyEqual(text, field.stringValue) else { return }
        field.setStringFromExternalBinding(text)
    }

    func controlTextDidBeginEditing(_ obj: Notification) {
        stroke = ToolPalette.focusRing
        strokeWidth = 1.5
        AppKitTextEditingConfiguration.configureCurrentFieldEditor(for: field)
        if field.alignment == .center { field.currentEditor()?.selectAll(nil) }
    }

    func controlTextDidChange(_ obj: Notification) {
        guard field.isEditable, (field.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
        onEdit?(field.stringValue)
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        stroke = flat ? .clear : ToolPalette.border
        strokeWidth = 0.5
        if field.isEditable { commit() }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.insertNewline(_:)), !textView.hasMarkedText() else { return false }
        control.window?.makeFirstResponder(nil)
        return true
    }

    func commit() {
        onEdit?(field.stringValue)
    }
}

final class ToolNumberInput: ToolOptionInput {
    private let range: ClosedRange<Int>
    private(set) var value: Int
    private let onChange: (Int) -> Void

    init(value: Int, range: ClosedRange<Int>, fieldWidth: CGFloat = 54, embedsFlat: Bool = false,
         onChange: @escaping (Int) -> Void) {
        self.value = value
        self.range = range
        self.onChange = onChange
        super.init(placeholder: String(range.lowerBound), fieldWidth: fieldWidth, embedsFlat: embedsFlat,
                   alignment: .center)
        display(value)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func display(_ value: Int) {
        self.value = min(range.upperBound, max(range.lowerBound, value))
        if field.currentEditor() == nil { display(String(self.value)) }
    }

    override func controlTextDidChange(_ obj: Notification) {
        guard field.isEditable, (field.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
        let digits = field.stringValue.filter(\.isNumber)
        if let number = Int(digits), number > range.upperBound {
            apply(range.upperBound)
        } else {
            display(digits)
        }
    }

    override func commit() {
        let entered = Int(field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)) ?? value
        apply(min(range.upperBound, max(range.lowerBound, entered)))
    }

    private func apply(_ number: Int) {
        display(String(number))
        guard number != value else { return }
        value = number
        onChange(number)
    }
}

final class ToolOptionSwitch: ToolSurface {
    let control = NSSwitch()
    private let label: NSTextField
    private let padding: CGFloat
    private let onChange: (Bool) -> Void

    init(title: String, isOn: Bool, inline: Bool = false, onChange: @escaping (Bool) -> Void) {
        label = .toolLabel(title, font: inline ? ToolFonts.bodyPlain : ToolFonts.bodyMedium(),
                           color: inline ? ToolPalette.textSecondary : ToolPalette.textPrimary)
        padding = inline ? 0 : 4
        self.onChange = onChange
        super.init(frame: .zero)
        control.controlSize = .small
        control.setAccessibilityLabel(title)
        label.setAccessibilityElement(false)
        control.target = self
        control.action = #selector(change)
        addSubview(control)
        addSubview(label)
        display(isOn)
        setLive(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        NSSize(width: padding * 2 + control.intrinsicContentSize.width + 6 + label.intrinsicContentSize.width,
               height: ToolMetrics.ControlHeight.compact28)
    }

    override func layout() {
        super.layout()
        let size = control.intrinsicContentSize
        control.frame = NSRect(origin: NSPoint(x: padding, y: bounds.midY - size.height / 2), size: size)
        let text = label.intrinsicContentSize
        label.frame = NSRect(origin: NSPoint(x: control.frame.maxX + 6, y: bounds.midY - text.height / 2), size: text)
    }

    override func mouseDown(with event: NSEvent) {
        if control.isEnabled { control.performClick(nil) }
    }

    func setLive(_ live: Bool) { control.isEnabled = live }

    func display(_ value: Bool) {
        control.state = value ? .on : .off
        control.setAccessibilityValue(value ? "已开启" : "已关闭")
    }

    @objc private func change() {
        guard control.isEnabled, window != nil else { return }
        let isOn = control.state == .on
        display(isOn)
        onChange(isOn)
    }
}
