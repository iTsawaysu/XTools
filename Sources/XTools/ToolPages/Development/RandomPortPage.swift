import XToolsCore
import AppKit
import Combine

@MainActor
final class RandomPortToolWorkspaceModel: ObservableObject {
    nonisolated static let toolID: ToolID = "random-port-generator"

    typealias Generator = () -> Int

    static let key = ToolWorkspaceKey<RandomPortToolWorkspaceModel>(toolID: toolID) { _ in
        RandomPortToolWorkspaceModel()
    }

    @Published private(set) var output: String?
    @Published private(set) var hasAttemptedGeneration = false

    private let generatePort: Generator

    init(_ generatePort: @escaping Generator = { Int.random(in: 1024...65535) }) {
        self.generatePort = generatePort
    }

    func generate() {
        hasAttemptedGeneration = true
        output = String(generatePort())
    }
}

final class RandomPortPageController: ToolPageController {
    private let workspace: RandomPortToolWorkspaceModel
    private lazy var copyButton = ToolActionButton("复制", symbol: IndexActionSymbol.copy, style: .icon) { [weak self] in
        self?.copyPort()
    }
    private lazy var result = RandomPortResult(copyButton: copyButton)

    private func copyPort() {
        guard let output = workspace.output else { return }
        copyText(output, from: copyButton)
    }

    init(workspace: RandomPortToolWorkspaceModel) {
        self.workspace = workspace
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let page = ToolPageView("随机端口", subtitle: "生成 1024-65535 范围内的随机端口号。",
                                semantic: .naturalHeightShortResultPanel)
        let refresh = ToolActionButton("重新生成", symbol: IndexActionSymbol.refresh, style: .secondary,
                                       action: workspace.generate)
        let panel = ToolPanelView("结果", content: result, accessory: refresh)
        page.addSection(panel, height: ToolPanelView.height(forContent: result.contentHeight))
        view = page
        workspace.$output.sink { [weak self] value in
            guard let self else { return }
            self.result.display(value, animated: self.entryGeneration > 0 && !self.reduceMotion)
        }.store(in: &observations)
    }

    override func setEntryGeneration(_ generation: Int) {
        super.setEntryGeneration(generation)
        guard isViewLoaded else { return }
        result.setLive(generation > 0)
        // 首次进入才生成，停靠回访和重建控制器均保留窗口里的结果。
        if generation > 0 && !workspace.hasAttemptedGeneration { workspace.generate() }
    }
}

private final class RandomPortResult: ToolSurface {
    private let copyButton: ToolActionButton
    private let value = NSTextField.toolLabel("", font: ToolFonts.heroValue(rounded: true), color: ToolPalette.accentHover)
    private let outgoing = NSTextField.toolLabel("", font: ToolFonts.heroValue(rounded: true), color: ToolPalette.accentHover)
    private let icon = NSImageView()
    private let title = NSTextField.toolLabel("等待生成", font: ToolFonts.bodyMedium())
    private let message = NSTextField.toolLabel("点击重新生成获取随机端口。", font: ToolFonts.body, color: ToolPalette.textSecondary)

    var contentHeight: CGFloat { 92 + value.intrinsicContentSize.height }

    init(copyButton: ToolActionButton) {
        self.copyButton = copyButton
        super.init(frame: .zero)
        icon.image = NSImage(systemSymbolName: "number", accessibilityDescription: nil)
        icon.symbolConfiguration = .init(pointSize: ToolMetrics.IconSize.large, weight: .regular)
        icon.contentTintColor = ToolPalette.textTertiary
        icon.setAccessibilityElement(false)
        outgoing.setAccessibilityElement(false)
        outgoing.alphaValue = 0
        outgoing.wantsLayer = true
        value.wantsLayer = true
        value.alignment = .center
        outgoing.alignment = .center
        for view in [icon as NSView, title, message, outgoing, value, copyButton] { addSubview(view) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func setLive(_ live: Bool) {
        value.isSelectable = live
        if !live {
            outgoing.layer?.removeAnimation(forKey: "port")
            value.layer?.removeAnimation(forKey: "port")
        }
    }

    func display(_ output: String?, animated: Bool) {
        for view in [icon as NSView, title, message] { view.isHidden = output != nil }
        copyButton.isHidden = output == nil
        value.isHidden = output == nil
        let next = output ?? ""
        guard next != value.stringValue else { return }
        if value.currentEditor() != nil { window?.makeFirstResponder(nil) }
        copyButton.resetCopyFeedback()
        outgoing.stringValue = value.stringValue
        value.stringValue = next
        needsLayout = true
        guard animated, !outgoing.stringValue.isEmpty, window != nil else { return }
        // 先退旧值，再让新值上移。静态终态始终是新值，连续生成覆盖前一组动画。
        animate(outgoing, entering: false)
        animate(value, entering: true)
    }

    private func animate(_ field: NSTextField, entering: Bool) {
        guard let layer = field.layer else { return }
        let animation = CAAnimationGroup()
        animation.duration = entering ? ToolMotion.Duration.quick : ToolMotion.Duration.micro
        animation.timingFunction = entering ? ToolMotion.AppKitPreset.pageEnter.timingFunction
                                             : ToolMotion.AppKitPreset.controlFeedback.timingFunction
        animation.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) + (entering ? 0.06 : 0)
        animation.fillMode = .backwards
        let rise = ToolMotion.Distance.valueSwapRise * (layer.isGeometryFlipped ? 1 : -1)
        let movement = CABasicAnimation(keyPath: "transform.translation.y")
        movement.fromValue = entering ? rise : 0
        movement.toValue = entering ? 0 : -rise
        movement.duration = animation.duration
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = entering ? 0 : 1
        fade.toValue = entering ? 1 : 0
        fade.duration = animation.duration
        animation.animations = [movement, fade]
        layer.add(animation, forKey: "port")
    }

    override func layout() {
        super.layout()
        if value.isHidden {
            icon.frame = NSRect(x: bounds.midX - 16, y: bounds.midY - 39, width: 32, height: 32)
            for (field, y) in [(title, icon.frame.maxY + 8), (message, icon.frame.maxY + 30)] {
                let size = field.intrinsicContentSize
                field.frame = NSRect(x: bounds.midX - size.width / 2, y: y, width: size.width, height: size.height)
            }
            return
        }
        let button = copyButton.intrinsicContentSize
        for field in [outgoing, value] {
            let size = field.intrinsicContentSize
            field.frame = NSRect(x: bounds.midX - (size.width + button.width + 12) / 2, y: bounds.midY - size.height / 2,
                                 width: size.width, height: size.height)
        }
        copyButton.frame = NSRect(x: value.frame.maxX + 12, y: bounds.midY - button.height / 2,
                                  width: button.width, height: button.height)
    }
}
