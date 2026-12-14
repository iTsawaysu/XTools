import AppKit
import XToolsCore

/// 单行搜索和工具输入使用相同的字段编辑器、撤销基线及组合输入保护。
class ToolInputView: ToolSurface, NSTextFieldDelegate {
    let field: IndexCaretTextField
    fileprivate let box = ToolSurface()
    fileprivate let maxWidth: CGFloat
    private let onChange: (String) -> Void
    private var diagnostic: ToolInputDiagnostic?
    private weak var panel: ToolPanelView?
    private weak var page: ToolPageView?

    init(_ placeholder: String, field: IndexCaretTextField = IndexCaretTextField(frame: .zero), alignment: NSTextAlignment = .left, maxWidth: CGFloat = .greatestFiniteMagnitude,
         onChange: @escaping (String) -> Void) {
        self.field = field
        self.onChange = onChange
        self.maxWidth = maxWidth
        super.init(frame: .zero)
        box.stroke = ToolPalette.border
        box.fill = ToolPalette.editorBackground
        box.radius = ToolMetrics.CornerRadius.field
        AppKitTextEditingConfiguration.applyBorderlessBodyStyle(
            field, placeholder: placeholder, alignment: alignment, contentInsets: .init(leading: 11, trailing: 11)
        )
        field.delegate = self
        field.setAccessibilityLabel(placeholder)
        addSubview(box)
        box.addSubview(field)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    var error: String? {
        didSet {
            guard error != oldValue else { return }
            diagnostic?.closeDetails()
            if let error, !error.isEmpty {
                let banner = diagnostic ?? ToolInputDiagnostic()
                if banner.superview == nil { addSubview(banner) }
                diagnostic = banner
                banner.display(error)
                if oldValue?.isEmpty != false, page?.isLive == true {
                    banner.owner?.toastCenter?.announce(error)
                }
            } else {
                diagnostic?.removeFromSuperview()
                diagnostic = nil
            }
            applyOutline()
            needsLayout = true
            page?.needsLayout = true
        }
    }

    private func applyOutline() {
        panel?.stroke = diagnostic == nil ? .clear : ToolPalette.error.withAlphaComponent(0.55)
        panel?.strokeWidth = diagnostic == nil ? 0.5 : 1
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        page?.inputs.remove(self)
        let parents = sequence(first: self as NSView, next: \.superview)
        panel = parents.first { $0 is ToolPanelView } as? ToolPanelView
        page = window == nil ? nil : parents.first { $0 is ToolPageView } as? ToolPageView
        page?.inputs.add(self)
        applyOutline()
        setLive(page?.isLive ?? (window != nil))
    }

    func setLive(_ live: Bool) {
        field.isEditable = live
        field.isSelectable = live
        if !live {
            setFocused(false)
            diagnostic?.closeDetails()
        }
    }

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
        guard selector == #selector(NSResponder.insertNewline(_:)), !textView.hasMarkedText() else { return false }
        control.window?.makeFirstResponder(nil)
        return true
    }

    func display(_ value: String) {
        guard !ExactUTF8Identity.isExactlyEqual(value, field.stringValue),
              (field.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
        field.setStringFromExternalBinding(value)
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        ToolMetrics.ControlHeight.field38 + (diagnostic == nil ? 0 : ToolInputDiagnostic.height)
    }

    override func layout() {
        super.layout()
        diagnostic?.frame = CGRect(x: 0, y: 0,
                                   width: bounds.width, height: ToolInputDiagnostic.height)
        box.frame = CGRect(x: 0, y: diagnostic == nil ? 0 : ToolInputDiagnostic.height,
                           width: min(bounds.width, maxWidth), height: ToolMetrics.ControlHeight.field38)
        field.frame = box.bounds
    }
}

final class ToolSearchView: ToolInputView {
    private let glass = NSImageView()
    private let clear: ToolActionButton

    init(_ placeholder: String, clearTitle: String, maxWidth: CGFloat = 320, onChange: @escaping (String) -> Void) {
        let field = IndexCaretTextField(frame: .zero)
        clear = ToolActionButton(clearTitle, symbol: IndexActionSymbol.searchClear, style: .icon) { [weak field] in
            onChange("")
            if let field { field.window?.makeFirstResponder(field) }
        }
        super.init(placeholder, field: field, maxWidth: maxWidth, onChange: onChange)
        field.contentInsets = .init(leading: 32, trailing: 40)
        glass.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)
        glass.symbolConfiguration = .init(pointSize: ToolMetrics.IconSize.small, weight: .medium)
        glass.contentTintColor = ToolPalette.textSecondary
        glass.setAccessibilityElement(false)
        box.addSubview(glass)
        box.addSubview(clear)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func display(_ query: String) {
        clear.isHidden = query.isEmpty
        super.display(query)
    }

    override func layout() {
        super.layout()
        box.frame = CGRect(x: 2, y: 1, width: min(maxWidth, max(0, bounds.width - 4)), height: ToolMetrics.ControlHeight.field38)
        field.frame = box.bounds
        glass.frame = CGRect(x: 11, y: 12, width: 14, height: 14)
        clear.frame = CGRect(x: box.bounds.width - 28, y: 7, width: 24, height: 24)
    }
}
