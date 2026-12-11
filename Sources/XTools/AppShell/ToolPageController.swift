import AppKit
import Combine

/// 工作区归窗口所有。控制器只持有本次挂载的控件、观察和焦点。
@MainActor
class ToolPageController: NSViewController {
    var toastCenter: ToolToastCenter?
    var pasteboard: NSPasteboard?
    var fileInputPanelClient: FileInputPanelClient = .unavailable
    var fileOutputPanelClient: FileOutputPanelClient = .unavailable
    var reduceMotion = false
    var observations = Set<AnyCancellable>()
    private(set) var entryGeneration = 0
    var traceContext: ToolPageEntryTraceContext?
    private(set) var focusRequest: Task<Void, Never>?
    var initialFocus: NSView? { nil }
    func didFocusField() {}

    func copyText(_ value: String, from button: ToolActionButton) {
        guard entryGeneration > 0, button.isLive, !value.isEmpty else { return }
        guard IndexPasteboard.copyString(value, to: pasteboard) else {
            toastCenter?.show(ToolFeedbackCopy.clipboardWriteFailure, tone: .error)
            return
        }
        toastCenter?.show(ToolFeedbackCopy.copied, tone: .success)
        button.confirmCopy()
    }

    /// 分段替换仅淡入新内容，避免过渡快照带出旧页中的明文。
    func settleContent(_ content: NSView) {
        guard entryGeneration > 0, !reduceMotion, !ToolMotion.systemReduceMotionEnabled else { return }
        content.wantsLayer = true
        let motion = ToolMotion.AppKitPreset.controlFeedback
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.94
        fade.toValue = 1
        fade.duration = motion.duration
        fade.timingFunction = motion.timingFunction
        content.layer?.add(fade, forKey: "contentSettle")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        updateInteraction()
    }

    private func updateInteraction() {
        let live = entryGeneration > 0
        (view as? ToolPageView)?.isLive = live
        if let field = initialFocus as? NSTextField {
            field.isEditable = live
            field.isSelectable = live
        } else if let editor = initialFocus as? NSTextView {
            editor.isEditable = live
            editor.isSelectable = live
        }
    }

    func setEntryGeneration(_ generation: Int) {
        guard generation != entryGeneration else { return }
        entryGeneration = generation
        focusRequest?.cancel()
        guard generation > 0 else {
            guard isViewLoaded else { return }
            defer { updateInteraction() }
            guard let window = view.window else { return }
            // NSTextField 的 field editor 属于窗口，不能用 isDescendant 单独判断。
            if let responder = window.firstResponder as? NSView,
               responder.isDescendant(of: view) || (initialFocus as? NSTextField)?.currentEditor() === responder {
                window.makeFirstResponder(nil)
            }
            return
        }
        updateInteraction()
        (view as? ToolPageView)?.animateHeader(reduceMotion: reduceMotion)
        if let field = initialFocus as? NSTextField {
            ToolPageEntryTrace.inputFocusRequested(traceContext, placeholder: field.placeholderString ?? "")
        }
        requestFocus()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        if entryGeneration > 0, focusRequest == nil { requestFocus() }
    }

    func requestFocus() {
        focusRequest?.cancel()
        focusRequest = Task { @MainActor [weak self] in
            await Task.yield()
            guard !Task.isCancelled, let self else { return }
            self.focusRequest = nil
            guard self.entryGeneration > 0,
                  let target = self.initialFocus, let window = target.window,
                  (window.contentView as? RootView)?.showsCommandPalette != true,
                  window.attachedSheet == nil, NSApp.modalWindow == nil else { return }
            guard window.makeFirstResponder(target), let field = target as? NSTextField,
                  let editor = field.currentEditor(), window.firstResponder === editor else { return }
            editor.selectedRange = NSRange(location: (field.stringValue as NSString).length, length: 0)
            AppKitTextEditingConfiguration.configureCurrentFieldEditor(for: field)
            self.didFocusField()
            ToolPageEntryTrace.inputFocusCompleted(self.traceContext, placeholder: field.placeholderString ?? "")
        }
    }
}
