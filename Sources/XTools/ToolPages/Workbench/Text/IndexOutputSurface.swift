import AppKit

/// 同一模式内只更新文档。切换源码、预览或处理状态时，先停用旧视图并撤回它的图片授权。
final class IndexOutputSurface: ToolSurface {
    private weak var owner: ToolPageController?
    private var content: NSView?
    private var live = false
    var reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
        didSet { (content as? IndexCodeViewerSurface)?.reduceTransparency = reduceTransparency }
    }

    init(owner: ToolPageController) {
        self.owner = owner
        super.init(frame: .zero)
        radius = ToolMetrics.CornerRadius.field
        fill = ToolPalette.editorBackground
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func display(_ text: String, syntax: IndexSyntaxKind?, presentation: IndexTextConversionOutputPresentation,
                 processing: String?, authorizationGeneration: Int, label: String) {
        let placeholder = IndexEmptyStateCopy.outputWillShowHere
        if let processing {
            let status = mount { ToolResultStatus() }
            status.display(processing, busy: live)
            status.setAccessibilityLabel(processing)
            return
        }
        switch presentation {
        case .standard:
            let code = mount { IndexCodeViewerSurface(text: text, syntax: syntax, embedsFlat: true) }
            code.owner = owner
            code.reduceTransparency = reduceTransparency
            code.setAccessibilityLabel(label)
            code.display(text, syntax: syntax)
        case .nativeReadOnlyText:
            let source: IndexReadOnlyTextSurface = mount {
                let view = IndexReadOnlyTextSurface(text: text, placeholder: placeholder, fillsHeight: true)
                view.fill = .clear
                view.stroke = .clear
                view.strokeWidth = 0
                return view
            }
            source.textView.setAccessibilityLabel(label)
            source.display(text)
        case .markdownPreview:
            let preview = mount { IndexMarkdownPreviewSurface(placeholder: placeholder, accessibilityTitle: label) }
            preview.display(text, authorizationGeneration: authorizationGeneration)
        }
    }

    private func mount<Content: NSView>(_ make: () -> Content) -> Content {
        if let visible = content as? Content { return visible }
        let wasLive = live
        setLive(false)
        content?.removeFromSuperview()
        let next = make()
        content = next
        next.frame = bounds
        next.autoresizingMask = [.width, .height]
        addSubview(next)
        setLive(wasLive)
        if wasLive { owner?.settleContent(next) }
        return next
    }

    func revokeRemoteImages() { (content as? IndexMarkdownPreviewSurface)?.revokeRemoteImages() }

    func setLive(_ live: Bool) {
        self.live = live
        switch content {
        case let code as IndexCodeViewerSurface: code.setLive(live)
        case let source as IndexReadOnlyTextSurface: source.setLive(live)
        case let preview as IndexMarkdownPreviewSurface: preview.setLive(live)
        case let status as ToolResultStatus: status.display(status.accessibilityLabel() ?? "", busy: live)
        default: break
        }
    }
}
