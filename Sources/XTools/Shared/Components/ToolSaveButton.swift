import AppKit
import XToolsCore

/// 保存使用点击时的完整结果。窗口停用或输出更新后不再把完成反馈附在新结果上。
final class ToolSaveButton: ToolSurface {
    private weak var owner: ToolPageController?
    private let fileName: String
    private let saveClient: any IndexTextConversionTextSaving
    private var text = ""
    private var fresh = true
    private var saving = false
    private let expiry = IndexEphemeralActionFeedbackExpiry()
    private var feedback = IndexEphemeralActionFeedbackState()
    private lazy var button = ToolActionButton("保存", style: .secondary) { [weak self] in self?.save() }

    init(owner: ToolPageController, fileName: String,
         saveClient: any IndexTextConversionTextSaving = AppKitIndexTextConversionTextSaver()) {
        self.owner = owner
        self.fileName = fileName
        self.saveClient = saveClient
        super.init(frame: .zero)
        addSubview(button)
        button.setActionLabel("保存输出")
        button.isEnabled = false
        button.onPark = { [weak self] in self?.resetFeedback() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { button.intrinsicContentSize }
    override func layout() {
        super.layout()
        button.frame = bounds
    }

    func display(_ text: String, fresh: Bool = true) {
        if !fresh || !ExactUTF8Identity.isExactlyEqual(text, self.text) { resetFeedback() }
        self.text = text
        self.fresh = fresh
        button.isEnabled = fresh && !text.isEmpty && !saving
    }

    private func save() {
        guard let owner, owner.entryGeneration > 0, button.isEnabled else { return }
        let generation = owner.entryGeneration
        let panel = owner.fileOutputPanelClient
        saving = true
        button.isEnabled = false
        Task { @MainActor [weak self, saveClient, text, fileName] in
            let result = await saveClient.saveText(text, fileName: fileName, outputPanel: panel)
            guard let self else { return }
            saving = false
            button.isEnabled = fresh && !self.text.isEmpty
            guard self.owner?.entryGeneration == generation, button.isLive else { return }
            switch result {
            case .saved:
                self.owner?.toastCenter?.show(ToolFeedbackCopy.savedOutput, tone: .success)
                guard fresh, ExactUTF8Identity.isExactlyEqual(self.text, text) else { return }
                feedback.trigger()
                updateButton()
                expiry.start(generation: feedback.generation) { [weak self] generation in
                    guard let self, self.feedback.finish(generation: generation) else { return }
                    self.updateButton()
                }
            case .failed:
                self.owner?.toastCenter?.show("无法保存输出", tone: .error)
            case .cancelled:
                break
            }
        }
    }

    private func resetFeedback() {
        expiry.cancel()
        if feedback.finish(generation: feedback.generation) { updateButton() }
    }

    private func updateButton() {
        let saved = feedback.isPresented
        button.title = saved ? "已保存" : "保存"
        button.contentTintColor = saved ? ToolPalette.success : ToolPalette.textSecondary
        button.setActionLabel(saved ? "已保存" : "保存输出")
        invalidateIntrinsicContentSize()
        superview?.needsLayout = true
    }
}
