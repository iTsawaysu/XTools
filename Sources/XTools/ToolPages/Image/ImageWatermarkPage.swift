import AppKit
import XToolsCore
import Combine

typealias ImageWatermarkPreviewRenderer = @Sendable (
    _ previewData: Data,
    _ sourcePixelWidth: Int,
    _ sourcePixelHeight: Int,
    _ recipe: ImageWatermarkRecipe
) throws -> Data

@MainActor
final class ImageWatermarkPreviewSession: ObservableObject {
    @Published private(set) var image: NSImage?
    @Published private(set) var data: Data?
    @Published private(set) var error: String?
    @Published private(set) var isRendering = false

    private let workGate = AsyncWorkGate()

    /// 零 PNG 编解码往返的实时预览直出通道：直接基于已解码底图 CGImage 绘制并生成 NSImage。
    func render(
        baseImage: CGImage,
        sourcePixelWidth: Int,
        sourcePixelHeight: Int,
        recipe: ImageWatermarkRecipe
    ) {
        invalidate(keepingImage: true)
        isRendering = true
        let currentGeneration = workGate.token

        struct SendableCGImage: @unchecked Sendable {
            let image: CGImage
        }
        enum DirectPreviewOutcome: Sendable {
            case success(SendableCGImage)
            case failure
            case cancelled
        }

        let sendableBase = SendableCGImage(image: baseImage)
        workGate.runDetached {
            do {
                try Task.checkCancellation()
                let cg = try ImageProcessor.watermarkPreviewImage(
                    baseImage: sendableBase.image,
                    sourcePixelWidth: sourcePixelWidth,
                    sourcePixelHeight: sourcePixelHeight,
                    recipe: recipe
                )
                try Task.checkCancellation()
                return DirectPreviewOutcome.success(SendableCGImage(image: cg))
            } catch is CancellationError {
                return .cancelled
            } catch {
                return .failure
            }
        } publish: { [weak self] outcome in
            guard let self, self.workGate.isCurrent(currentGeneration) else { return }
            self.isRendering = false
            switch outcome {
            case .success(let box):
                self.image = NSImage(
                    cgImage: box.image,
                    size: NSSize(width: box.image.width, height: box.image.height)
                )
                self.data = nil
                self.error = nil
            case .failure:
                self.image = nil
                self.data = nil
                self.error = "水印预览生成失败。"
            case .cancelled:
                break
            }
        }
    }

    func render(
        previewData: Data,
        sourcePixelWidth: Int,
        sourcePixelHeight: Int,
        recipe: ImageWatermarkRecipe,
        renderer: @escaping ImageWatermarkPreviewRenderer = { data, width, height, recipe in
            try ImageProcessor.watermarkPreview(
                data: data,
                sourcePixelWidth: width,
                sourcePixelHeight: height,
                recipe: recipe
            )
        }
    ) {
        invalidate(keepingImage: true)
        isRendering = true
        let currentGeneration = workGate.token

        enum PreviewOutcome: Sendable {
            case success(Data)
            case failure
            case cancelled
        }

        workGate.runDetached {
            do {
                try Task.checkCancellation()
                let data = try renderer(previewData, sourcePixelWidth, sourcePixelHeight, recipe)
                try Task.checkCancellation()
                return PreviewOutcome.success(data)
            } catch is CancellationError {
                return .cancelled
            } catch {
                return .failure
            }
        } publish: { [weak self] outcome in
            guard let self, self.workGate.isCurrent(currentGeneration) else { return }
            self.isRendering = false
            switch outcome {
            case .success(let data):
                guard let image = NSImage(data: data) else {
                    self.image = nil
                    self.data = nil
                    self.error = "水印预览生成失败。"
                    return
                }
                self.image = image
                self.data = data
                self.error = nil
            case .failure:
                self.image = nil
                self.data = nil
                self.error = "水印预览生成失败。"
            case .cancelled:
                break
            }
        }
    }

    func invalidate(keepingImage: Bool) {
        workGate.invalidate()
        isRendering = false
        error = nil
        if !keepingImage {
            image = nil
            data = nil
        }
    }

    func reset() {
        invalidate(keepingImage: false)
    }

}

@MainActor
final class ImageWatermarkToolWorkspaceModel: ObservableObject {
    /// 并入「图片处理」Hub 后与四段共用 toolID，slot 隔离各自的源图与结果；
    /// 偏好键沿用合并前的 imageWatermark.* 命名。
    static let key = ToolWorkspaceKey<ImageWatermarkToolWorkspaceModel>(toolID: ImageHubWorkspaceModel.toolID, slot: "watermark") { preferences in
        ImageWatermarkToolWorkspaceModel(preferences: preferences)
    }

    let session = ImageProcessedOutputSession()
    let previewSession = ImageWatermarkPreviewSession()
    let previewDebouncer = IndexDebouncer()
    let finalDebouncer = IndexDebouncer()

    @Published var watermarkText = "Watermark"
    @Published var opacity: Double {
        didSet { preferences.set(opacity, for: MediaToolPreferenceKeys.imageWatermarkOpacity) }
    }
    @Published var sizeRatio: Double {
        didSet { preferences.set(sizeRatio, for: MediaToolPreferenceKeys.imageWatermarkSizeRatio) }
    }
    @Published var position: ImageWatermarkPosition {
        didSet { preferences.set(position, for: MediaToolPreferenceKeys.imageWatermarkPosition) }
    }
    @Published var textColor: ImageWatermarkTextColor {
        didSet { preferences.set(textColor, for: MediaToolPreferenceKeys.imageWatermarkColor) }
    }

    private let preferences: ToolPreferenceStore

    init(preferences: ToolPreferenceStore) {
        self.preferences = preferences
        opacity = preferences.value(for: MediaToolPreferenceKeys.imageWatermarkOpacity)
        sizeRatio = preferences.value(for: MediaToolPreferenceKeys.imageWatermarkSizeRatio)
        position = preferences.value(for: MediaToolPreferenceKeys.imageWatermarkPosition)
        textColor = preferences.value(for: MediaToolPreferenceKeys.imageWatermarkColor)
    }

}

private enum WatermarkPreviewCadence {
    case immediate
    case debounced
}

private extension ImageWatermarkToolWorkspaceModel {
    private static let previewDebounceDelay: Duration = .milliseconds(90)
    private static let finalDebounceDelay: Duration = .milliseconds(650)

    var sizePercent: Int {
        Int((sizeRatio * 100).rounded())
    }

    private var recipe: ImageWatermarkRecipe {
        recipe(for: session.source)
    }

    func recipe(for selection: ImageInputSelection?) -> ImageWatermarkRecipe {
        let pixelWidth = selection?.metadata.pixelWidth ?? 1
        let pixelHeight = selection?.metadata.pixelHeight ?? 1
        return ImageWatermarkRecipe(
            text: watermarkText,
            opacity: opacity,
            fontSize: ImageWatermarkSizing.fontSize(
                text: watermarkText,
                sizeRatio: sizeRatio,
                pixelWidth: pixelWidth,
                pixelHeight: pixelHeight
            ),
            position: position,
            color: textColor
        )
    }

    func renderInitialPreview(_ selection: ImageInputSelection) {
        previewDebouncer.cancel()
        finalDebouncer.cancel()
        guard !recipe.text.isEmpty else {
            previewSession.reset()
            return
        }
        renderPreview(selection: selection, recipe: recipe(for: selection))
    }

    func recipeDidChange(previewCadence: WatermarkPreviewCadence) {
        previewDebouncer.cancel()
        finalDebouncer.cancel()
        previewSession.invalidate(keepingImage: true)

        guard let selection = session.source else {
            if recipe.text.isEmpty {
                previewSession.reset()
            }
            return
        }
        session.clearOutput()

        guard !recipe.text.isEmpty else {
            previewSession.reset()
            return
        }

        let sourceImage = selection.image
        let pendingRecipe = recipe
        switch previewCadence {
        case .immediate:
            renderPreview(selection: selection, recipe: pendingRecipe)
        case .debounced:
            previewDebouncer.schedule(Self.previewDebounceDelay) { [weak self] in
                guard let self, session.sourceImage === sourceImage else { return }
                guard let currentSelection = session.source else { return }
                renderPreview(selection: currentSelection, recipe: pendingRecipe)
            }
        }
        finalDebouncer.schedule(Self.finalDebounceDelay) { [weak self] in
            guard let self, session.sourceImage === sourceImage else { return }
            session.renderInBackground(operation: .watermark, watermarkRenderer(recipe: pendingRecipe))
        }
    }

    func applyFinalImmediately() {
        finalDebouncer.cancel()
        guard session.source != nil, !recipe.text.isEmpty else { return }
        session.clearOutput()
        session.renderInBackground(operation: .watermark, watermarkRenderer())
    }

    func renderPreview(selection: ImageInputSelection, recipe: ImageWatermarkRecipe) {
        if let cgBase = selection.image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            previewSession.render(
                baseImage: cgBase,
                sourcePixelWidth: selection.metadata.pixelWidth,
                sourcePixelHeight: selection.metadata.pixelHeight,
                recipe: recipe
            )
            return
        }
        previewSession.render(
            previewData: selection.previewData,
            sourcePixelWidth: selection.metadata.pixelWidth,
            sourcePixelHeight: selection.metadata.pixelHeight,
            recipe: recipe
        )
    }

    func watermarkRenderer(recipe: ImageWatermarkRecipe? = nil) -> ImageBackgroundOutputRenderer {
        let currentRecipe = recipe ?? self.recipe
        return { selection in
            try ImageProcessor.watermark(
                data: selection.data,
                sourceFilenameExtension: selection.filenameExtension,
                recipe: currentRecipe,
                outputFormat: nil
            )
        }
    }

    func resetPreview() {
        previewDebouncer.cancel()
        finalDebouncer.cancel()
        previewSession.reset()
    }
}

final class ImageSubmitField: ToolOptionInput {
    var onSubmit: (() -> Void)?

    override func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.insertNewline(_:)), !textView.hasMarkedText() else { return false }
        onSubmit?()
        control.window?.makeFirstResponder(nil)
        return true
    }
}

final class ImageWatermarkContent: ImageProcessedContent {
    private let workspace: ImageWatermarkToolWorkspaceModel
    private let pane = IndexImageComparisonPane()
    private let draft = ImageSubmitField(placeholder: "水印文字", fieldWidth: 248, embedsFlat: false)
    private let text = ImageSubmitField(placeholder: "水印文字", fieldWidth: 200, embedsFlat: false)
    private let alphaLabel = ImageInspectorFactRow()
    private let sizeLabel = ImageInspectorFactRow()
    private let alpha: IndexSlider
    private let size: IndexSlider
    private let colors: NumberConversionOptions
    private lazy var position = ToolActionButton("位置", symbol: "square.grid.3x3", style: .secondary) {
        [weak self] in self?.openPositions()
    }
    private var popup: NSPopover?

    init(owner: ToolPageController, workspace: ImageWatermarkToolWorkspaceModel) {
        self.workspace = workspace
        alpha = IndexSlider("水印透明度", range: MediaToolPreferenceKeys.imageWatermarkOpacityRange, step: 0) {
            workspace.opacity = $0
            workspace.recipeDidChange(previewCadence: .debounced)
        }
        size = IndexSlider("水印大小", range: ImageWatermarkSizing.ratioRange, step: 0.01) {
            workspace.sizeRatio = $0
            workspace.recipeDidChange(previewCadence: .debounced)
        }
        colors = NumberConversionOptions(items: [("white", "白色"), ("black", "黑色")], accessibilityLabel: "颜色") { key in
            guard let value = ImageWatermarkTextColor(rawValue: key), value != workspace.textColor else { return }
            workspace.textColor = value
            workspace.recipeDidChange(previewCadence: .immediate)
        }
        super.init(owner: owner, session: workspace.session, workflow: .watermark, operation: .watermark,
                   basename: "watermarked", empty: "选择图片开始添加水印", title: "水印设置",
                   replace: "更换要添加水印的图片", clear: "清除当前水印图片",
                   renderer: { workspace.watermarkRenderer() }, onSelection: { workspace.renderInitialPreview($0) })
        for field in [draft, text] {
            field.onEdit = {
                guard $0 != workspace.watermarkText else { return }
                workspace.watermarkText = $0
                workspace.recipeDidChange(previewCadence: .debounced)
            }
            field.onSubmit = { workspace.applyFinalImmediately() }
        }
        upload.input = draft
        stage.content = pane
        inspector.output.isHidden = true
        let column = inspector.settings
        column.label("水印文字")
        column.append(text)
        column.append(alphaLabel, height: 18)
        column.append(alpha, height: 24)
        column.append(sizeLabel, height: 18)
        column.append(size, height: 24)
        column.label("颜色")
        column.append(colors)
        column.label("位置")
        position.setActionLabel("水印位置")
        column.append(position, height: 28)
        observe(workspace)
        observe(workspace.previewSession)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func clear() {
        workspace.resetPreview()
        super.clear()
    }

    override func reject() {
        workspace.resetPreview()
        super.reject()
    }

    override func refresh() {
        super.refresh()
        let loaded = session.source != nil
        draft.display(workspace.watermarkText)
        text.display(workspace.watermarkText)
        draft.setLive(isLive && !loaded && !session.isProcessing)
        text.setLive(isLive && loaded)
        alpha.isLive = isLive && loaded
        size.isLive = isLive && loaded
        let percent = "\(Int(workspace.opacity * 100))%"
        alphaLabel.display("透明度", percent)
        alpha.display(workspace.opacity, text: percent)
        sizeLabel.display("大小", "\(workspace.sizePercent)% · 按宽度")
        size.display(workspace.sizeRatio, text: "\(workspace.sizePercent)%")
        colors.select(workspace.textColor.rawValue, reduceMotion: !isLive || owner?.reduceMotion == true)
        position.title = workspace.position.displayName
        position.setAccessibilityValue(position.title)
        if !isLive || !loaded { popup?.close() }
        let preview = workspace.previewSession
        let assessment = session.assessment(for: .watermark)
        let larger = assessment?.requiresExplicitLargerSave == true
        let bytes = assessment.map { ByteSizeFormatter.format(bytes: $0.output.byteCount) } ?? "—"
        let placeholder = preview.isRendering ? "正在更新水印预览…"
            : workspace.watermarkText.isEmpty ? "输入水印文字后显示成品预览" : "等待水印预览"
        let summary = preview.isRendering ? "正在更新预览…" : session.isProcessing ? "正在生成可保存原图…"
            : assessment.map { "\($0.output.format.displayName) · \(ImageOutputPresentation.sizeChangeText($0))" } ?? "等待生成"
        let value = assessment.map { "\($0.output.format.displayName)，\(bytes)，\(ImageOutputPresentation.sizeChangeText($0))" }
        pane.display(title: "水印成品", image: preview.image ?? session.outputImage, label: "水印成品预览",
                     value: value ?? placeholder, placeholder: placeholder, footer: summary, detail: bytes,
                     tone: larger ? ToolPalette.warning : ToolPalette.textPrimary,
                     summaryTone: larger ? ToolPalette.warning : ToolPalette.textSecondary,
                     updating: preview.isRendering, motion: .immediate)
        if loaded { stage.showError(session.error ?? preview.error) }
        inspector.update(title: "保存水印图片", help: session.isSaving ? "正在保存图片" : "保存水印图片",
                         enabled: session.output != nil && !session.isSaving && !session.isProcessing)
    }

    private func openPositions() {
        guard isLive else { return }
        if let popup, popup.isShown { popup.close(); return }
        let popup = NSPopover()
        let controller = NSViewController()
        let grid = ToolSurface(frame: CGRect(x: 0, y: 0, width: 116, height: 144))
        let header = NSTextField.toolLabel("水印位置", font: ToolFonts.groupHeader)
        header.frame = CGRect(x: 12, y: 10, width: 92, height: 18)
        grid.addSubview(header)
        for (index, item) in ImageWatermarkPosition.allCases.enumerated() {
            let selected = item == workspace.position
            let cell = ToolActionButton(item.displayName, symbol: selected ? "circle.inset.filled" : "circle.fill",
                                        style: .icon) { [weak self, weak popup] in
                guard let self, isLive else { return }
                if workspace.position != item {
                    workspace.position = item
                    workspace.recipeDidChange(previewCadence: .immediate)
                }
                popup?.close()
            }
            cell.setAccessibilitySelected(selected)
            cell.frame = CGRect(x: 12 + index % 3 * 32, y: 40 + index / 3 * 32, width: 28, height: 28)
            grid.addSubview(cell)
        }
        controller.view = grid
        popup.contentViewController = controller
        popup.behavior = .transient
        popup.show(relativeTo: position.bounds, of: position, preferredEdge: .minY)
        self.popup = popup
    }
}

private extension ImageWatermarkPosition {
    var displayName: String {
        switch self {
        case .topLeft: return "左上"
        case .topCenter: return "上中"
        case .topRight: return "右上"
        case .centerLeft: return "左中"
        case .center: return "居中"
        case .centerRight: return "右中"
        case .bottomLeft: return "左下"
        case .bottomCenter: return "下中"
        case .bottomRight: return "右下"
        }
    }
}
