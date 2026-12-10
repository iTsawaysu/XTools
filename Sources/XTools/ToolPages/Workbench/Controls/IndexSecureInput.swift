import SwiftUI

// MARK: - IndexSecureInput

/// Mono text field with an eye reveal-toggle for secrets (JWT secret, Basic
/// Auth password). The only sanctioned secure-input surface: while hidden the
/// text is masked and not selectable-copyable; the reveal button is the single
/// affordance that flips both.
struct IndexSecureInput: View {
    var placeholder: String
    @Binding var text: String
    @Binding var showsSecret: Bool
    /// Noun used in help/accessibility copy, e.g. "Secret" or "密码".
    var secretNoun: String = "密码"

    var body: some View {
        IndexTextInput(
            placeholder: placeholder,
            text: $text,
            secure: !showsSecret,
            allowsCopy: showsSecret,
            trailingInset: 36
        )
        .overlay(alignment: .trailing) {
            Button {
                showsSecret.toggle()
            } label: {
                Image(systemName: showsSecret ? "eye.slash" : "eye")
                    .font(.system(size: ToolMetrics.IconSize.medium, weight: .regular))
                    .foregroundStyle(showsSecret ? ToolTheme.accent : ToolTheme.textSecondary)
                    .toolMotionIconSwap(id: showsSecret)
            }
            .buttonStyle(ToolIconActionButtonStyle(isActive: showsSecret))
            .indexTooltip(showsSecret ? "隐藏\(secretNoun)" : "显示\(secretNoun)")
            .accessibilityLabel(showsSecret ? "隐藏\(secretNoun)" : "显示\(secretNoun)")
            .arrowCursorOnHover()
            .padding(.trailing, 6)
        }
        .accessibilityElement(children: .contain)
    }
}

import AppKit
import XToolsCore

/// 密文和明文各用原生编辑器。切换前撤下旧编辑器并清空撤销历史，
/// 防止离场后通过旧的明文编辑器恢复口令。
final class ToolSecureInput: ToolSurface, NSTextFieldDelegate {
    private(set) var field: NSTextField = IndexPaddedSecureTextField(frame: .zero)
    var showsSecret: Bool { !(field is NSSecureTextField) }
    private let placeholder: String
    private let secretNoun: String
    private let onChange: (String) -> Void
    private var live = false
    private lazy var eye = ToolActionButton("", symbol: "eye", style: .icon) { [weak self] in
        guard let self, self.live else { return }
        self.replaceField(reveal: !self.showsSecret)
    }

    init(_ placeholder: String, secretNoun: String = "密码", onChange: @escaping (String) -> Void) {
        self.placeholder = placeholder
        self.secretNoun = secretNoun
        self.onChange = onChange
        super.init(frame: .zero)
        fill = ToolPalette.editorBackground
        stroke = ToolPalette.border
        radius = ToolMetrics.CornerRadius.field
        addSubview(eye)
        installField()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: ToolMetrics.ControlHeight.field38)
    }

    override func layout() {
        super.layout()
        field.frame = bounds
        eye.frame = NSRect(x: bounds.width - 30, y: bounds.midY - 12, width: 24, height: 24)
    }

    func setLive(_ live: Bool) {
        self.live = live
        if !live {
            endEditing()
            conceal()
        }
        field.isEditable = live
        field.isSelectable = live
        eye.isEnabled = live
        eye.toolTip = live ? eye.accessibilityLabel() : nil
    }

    func conceal() {
        if showsSecret { replaceField(reveal: false) }
    }

    func clear() {
        endEditing()
        conceal()
        writeBaseline("")
    }

    func display(_ value: String) {
        guard !ExactUTF8Identity.isExactlyEqual(field.stringValue, value) else { return }
        if value.isEmpty { conceal() }
        let wasEditing = field.currentEditor() != nil
        endEditing()
        writeBaseline(value)
        if live, wasEditing { focus(at: nil) }
    }

    private func endEditing() {
        guard let editor = field.currentEditor(), let window, window.firstResponder === editor else { return }
        if !window.makeFirstResponder(nil) { field.abortEditing() }
    }

    private func writeBaseline(_ value: String) {
        if let secure = field as? IndexPaddedSecureTextField {
            secure.setStringFromExternalBinding(value)
        } else if let plain = field as? IndexCaretTextField {
            plain.setStringFromExternalBinding(value)
            // 明文使用每个 cell 自己的编辑器，退出编辑后它仍可能保留选区和撤销记录。
            let editor = (plain.cell as? IndexPaddedTextFieldCell)?.fieldEditor(for: plain)
            editor?.string = ""
            editor?.undoManager?.removeAllActions()
        }
    }

    private func replaceField(reveal: Bool) {
        let selection = field.currentEditor()?.selectedRange
        endEditing()
        let value = field.stringValue
        field.delegate = nil
        writeBaseline("")
        field.isEditable = false
        field.isSelectable = false
        field.removeFromSuperview()
        field = reveal ? IndexCaretTextField(frame: .zero) : IndexPaddedSecureTextField(frame: .zero)
        installField()
        field.stringValue = value
        if live, let selection { focus(at: selection) }
    }

    private func installField() {
        AppKitTextEditingConfiguration.applyBorderlessBodyStyle(
            field, placeholder: placeholder, alignment: .left, contentInsets: .init(leading: 11, trailing: 36)
        )
        field.setAccessibilityLabel(placeholder)
        field.isEditable = live
        field.isSelectable = live
        field.delegate = self
        field.frame = bounds
        addSubview(field, positioned: .below, relativeTo: eye)
        eye.image = NSImage(systemSymbolName: showsSecret ? "eye.slash" : "eye", accessibilityDescription: nil)
        eye.state = showsSecret ? .on : .off
        eye.contentTintColor = showsSecret ? ToolPalette.accent : ToolPalette.textSecondary
        eye.setActionLabel(showsSecret ? "隐藏\(secretNoun)" : "显示\(secretNoun)")
        eye.isEnabled = live
    }

    private func focus(at selection: NSRange?) {
        guard window?.makeFirstResponder(field) == true, let editor = field.currentEditor() else { return }
        AppKitTextEditingConfiguration.configureCurrentFieldEditor(for: field)
        let length = editor.string.utf16.count
        if let selection, selection.location != NSNotFound, selection.upperBound <= length {
            editor.selectedRange = selection
        } else {
            editor.selectedRange = NSRange(location: length, length: 0)
        }
    }

    func controlTextDidBeginEditing(_ notification: Notification) {
        AppKitTextEditingConfiguration.configureCurrentFieldEditor(for: field)
        stroke = ToolPalette.focusRing
        strokeWidth = 1.5
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        stroke = ToolPalette.border
        strokeWidth = 0.5
    }

    func controlTextDidChange(_ notification: Notification) {
        guard live, let source = notification.object as? NSTextField, source === field else { return }
        AppKitTextEditingConfiguration.configureCurrentFieldEditor(for: field)
        onChange(field.stringValue)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard live, control === field else { return true }
        if !showsSecret, selector == #selector(NSText.copy(_:)) || selector == #selector(NSText.cut(_:)) { return true }
        guard selector == #selector(NSResponder.insertNewline(_:)) else { return false }
        endEditing()
        return true
    }
}
