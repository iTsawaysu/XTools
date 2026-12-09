import AppKit

/// 事件监听器与所属窗口一同挂载，离开时立即断开，不影响其他窗口。
@MainActor
final class WindowChromeConfigurator: NSView {
    var navigation: ToolNavigationActions {
        didSet {
            if let window { installShortcuts(in: window) }
        }
    }
    private var mouseMonitor: Any?
    private let shortcutRouter = AppShortcutRouter()
    private var didClearInitialFocus = false

    init(navigation: ToolNavigationActions) {
        self.navigation = navigation
        super.init(frame: .zero)
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        detach()
        guard let window else { return }
        installShortcuts(in: window)
        installMouseMonitor(for: window)
        // 只清除启动时 AppKit 分给侧栏的默认焦点，不覆盖已发出的搜索或命令请求。
        guard !didClearInitialFocus else { return }
        didClearInitialFocus = true
        Task { @MainActor [weak self, weak window] in
            guard let self, let window, self.window === window,
                  self.navigation.viewModel.searchFocusToken == 0,
                  !self.navigation.viewModel.showsCommandPalette,
                  window.attachedSheet == nil else { return }
            window.makeFirstResponder(nil)
        }
    }

    private func installShortcuts(in window: NSWindow) {
        shortcutRouter.install(viewModel: navigation.viewModel, window: window, navigation: navigation)
    }

    func detach() {
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
        mouseMonitor = nil
        shortcutRouter.uninstall()
    }

    private func installMouseMonitor(for window: NSWindow) {
        mouseMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak window] event in
            guard let window, event.window === window else { return event }

            let clickedView = window.contentView.flatMap { contentView in
                let location = contentView.convert(event.locationInWindow, from: nil)
                return contentView.hitTest(location)
            }
            guard WindowTextEditingFocusPolicy.shouldDismissEditing(
                firstResponder: window.firstResponder,
                clickedView: clickedView
            ) else {
                return event
            }

            window.makeFirstResponder(nil)
            return event
        }
    }
}

// Ends an active AppKit text-editing session when the next click is not another
// editable text target. The original mouse event is still delivered.
@MainActor
enum WindowTextEditingFocusPolicy {
    static func shouldDismissEditing(
        firstResponder: NSResponder?,
        clickedView: NSView?
    ) -> Bool {
        guard isEditableTextResponder(firstResponder) else { return false }
        return !isEditingTarget(clickedView)
    }

    private static func isEditableTextResponder(_ responder: NSResponder?) -> Bool {
        if let textView = responder as? NSTextView {
            return textView.isEditable
        }
        if let textField = responder as? NSTextField {
            return textField.isEditable && textField.isEnabled
        }
        return false
    }

    private static func isEditingTarget(_ clickedView: NSView?) -> Bool {
        var candidate = clickedView
        while let view = candidate {
            if let textView = view as? NSTextView, textView.isEditable {
                return true
            }
            if let textField = view as? NSTextField,
               textField.isEditable,
               textField.isEnabled {
                return true
            }
            candidate = view.superview
        }
        return false
    }
}
