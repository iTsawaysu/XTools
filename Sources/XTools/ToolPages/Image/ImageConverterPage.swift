import XToolsCore
import AppKit
import Combine

@MainActor
final class ImageConverterToolWorkspaceModel: ObservableObject {
    static let key = ToolWorkspaceKey<ImageConverterToolWorkspaceModel>(toolID: ImageHubWorkspaceModel.toolID, slot: "converter") { preferences in
        ImageConverterToolWorkspaceModel(preferences: preferences)
    }

    let session = ImageBatchConversionSession()
    let pendingConversion = IndexDebouncer()

    @Published var targetFormat: ImageFileFormat {
        didSet {
            guard oldValue != targetFormat else { return }
            session.invalidateOutputsForSettingsChange()
            preferences.set(targetFormat, for: MediaToolPreferenceKeys.imageConverterTargetFormat)
        }
    }
    @Published var quality: Double {
        didSet {
            guard oldValue != quality else { return }
            session.invalidateOutputsForSettingsChange()
            preferences.set(quality, for: MediaToolPreferenceKeys.imageConverterQuality)
        }
    }
    @Published var transparencyFillMode: ImageTransparencyFillMode {
        didSet {
            guard oldValue != transparencyFillMode else { return }
            session.invalidateOutputsForSettingsChange()
            preferences.set(
                transparencyFillMode,
                for: MediaToolPreferenceKeys.imageConverterTransparencyFillMode
            )
        }
    }
    @Published var customTransparencyFillHex: String {
        didSet {
            guard oldValue != customTransparencyFillHex else { return }
            if transparencyFillMode == .custom { session.invalidateOutputsForSettingsChange() }
            guard let color = ImageRGBColor(hex: customTransparencyFillHex) else { return }
            preferences.set(
                color.hexString,
                for: MediaToolPreferenceKeys.imageConverterCustomTransparencyFillHex
            )
        }
    }

    var transparencyFill: ImageRGBColor? {
        transparencyFillMode.color(customHex: customTransparencyFillHex)
    }

    private let preferences: ToolPreferenceStore

    init(preferences: ToolPreferenceStore) {
        self.preferences = preferences
        targetFormat = preferences.value(for: MediaToolPreferenceKeys.imageConverterTargetFormat)
        quality = preferences.value(for: MediaToolPreferenceKeys.imageConverterQuality)
        transparencyFillMode = preferences.value(for: MediaToolPreferenceKeys.imageConverterTransparencyFillMode)
        customTransparencyFillHex = preferences.value(for: MediaToolPreferenceKeys.imageConverterCustomTransparencyFillHex)
    }

}

private extension ImageConverterToolWorkspaceModel {
    /// 目标格式候选 = 所有已导入图片源格式可用转换目标的交集；
    /// 交集为空（含任一源格式无目标）时提示"无可转换目标"。
    var outputFormats: [ImageFileFormat] {
        guard !session.items.isEmpty else { return [] }
        let available = ImageFileFormat.supportedOutputFormats
        var candidates: [ImageFileFormat]?
        for sourceFormat in Set(session.items.map(\.metadata.format)) {
            let targets = ImageFileFormat.conversionTargetFormats(sourceFormat: sourceFormat, supportedOutputFormats: available)
            if let current = candidates {
                candidates = current.filter { targets.contains($0) }
            } else {
                candidates = targets
            }
        }
        return candidates ?? []
    }

    var canConvert: Bool {
        !session.items.isEmpty
            && outputFormats.contains(targetFormat)
            && (!hasKnownTransparency || selectedTransparencyFill != nil)
    }

    var hasKnownTransparency: Bool {
        !targetFormat.preservesAlpha && session.items.contains { $0.metadata.transparency == .transparent }
    }

    var requiresTransparencyFill: Bool {
        guard !targetFormat.preservesAlpha else { return false }
        return session.items.contains { $0.metadata.transparency != .opaque }
    }

    var selectedTransparencyFill: ImageRGBColor? {
        transparencyFillMode.color(customHex: customTransparencyFillHex)
    }

    var saveButtonTitle: String {
        let requiresExplicitLargerSave: Bool = {
            guard let singleItem = session.singleItem,
                  case let .done(output) = singleItem.state else { return false }
            return output.requiresExplicitLargerSave
        }()
        return ImageOutputPresentation.saveTitle(
            requiresExplicitLargerSave: requiresExplicitLargerSave,
            fallback: session.completedCount > 1 ? "全部保存" : "转换并保存"
        )
    }

    var transparencyFillDisplayName: String {
        switch transparencyFillMode {
        case .unset:
            return "未选择"
        case .white:
            return "白色"
        case .black:
            return "黑色"
        case .custom:
            return selectedTransparencyFill?.hexString ?? "无效颜色"
        }
    }

    var transparencyFillAccessibilityValue: String {
        selectedTransparencyFill == nil ? "尚未选择" : transparencyFillDisplayName
    }

    var customTransparencyFillAccessibilityValue: String {
        selectedTransparencyFill?.hexString ?? "格式无效，请输入井号和六位十六进制颜色"
    }

    var transparencyError: String? {
        guard !canConvert, transparencyFillMode == .custom, requiresTransparencyFill, selectedTransparencyFill == nil else {
            return nil
        }
        return "自定义透明填充颜色无效：请输入 #RGB、#RGBA、#RRGGBB 或 #RRGGBBAA 格式的十六进制颜色。"
    }

    func scheduleConversion(after delay: Duration) {
        pendingConversion.schedule(delay) { [weak self] in self?.convert() }
    }

    func convert() {
        pendingConversion.cancel()
        ensureSupportedTargetFormat()
        guard canConvert else { session.clearOutputs(); return }
        session.convertAll(rendererProvider: converterRenderer)
    }

    func resumePendingConversions() {
        ensureSupportedTargetFormat()
        guard canConvert else { return }
        session.convertPendingItems(rendererProvider: converterRenderer)
    }

    func ensureSupportedTargetFormat() {
        guard !outputFormats.contains(targetFormat), let fallback = outputFormats.first else {
            return
        }
        targetFormat = fallback
        applyDefaultQualityForTarget()
    }

    func applyDefaultQualityForTarget() {
        guard let defaultQuality = targetFormat.defaultConversionQuality else { return }
        quality = defaultQuality
    }

    func normalizeCustomTransparencyFillHex() {
        // 无效输入保留原文并依赖 convert() 的就地诊断，不再静默重置为白色。
        guard let color = ImageRGBColor(hex: customTransparencyFillHex) else { return }
        customTransparencyFillHex = color.hexString
    }

    func converterRenderer() -> ImageBackgroundOutputRenderer {
        let format = targetFormat
        let outputQuality = quality
        let transparencyFill = selectedTransparencyFill

        return { input in
            let targets = ImageFileFormat.conversionTargetFormats(
                sourceFormat: input.metadata.format
            )
            guard let resolvedFormat = targets.contains(format) ? format : targets.first else {
                throw ImageProcessorError.unsupportedFormat(format)
            }

            return try ImageProcessor.convert(
                data: input.data,
                to: resolvedFormat,
                quality: resolvedFormat.supportsLossyQuality ? outputQuality : nil,
                maxPixelLength: nil,
                transparencyFill: transparencyFill
            )
        }
    }
}

final class ImageConverterContent: ImageWorkflowContent {
    private let workspace: ImageConverterToolWorkspaceModel
    private var session: ImageBatchConversionSession { workspace.session }
    private let formats = NSSegmentedControl()
    private var targets = [ImageFileFormat]()
    private let missing = NSTextField.toolLabel("无可转换目标", font: ToolFonts.label, color: ToolPalette.warning)
    private let qualityLabel = ImageInspectorFactRow()
    private let quality: IndexSlider
    private let transparency = ImageColumn()
    private let fills: NumberConversionOptions
    private let hex = ImageSubmitField(placeholder: "#RGB 或 #RRGGBB", fieldWidth: 190, embedsFlat: false, alignment: .center)
    private let facts = ImageOutputFacts()
    private let aggregate = NSTextField.toolLabel("", font: ToolFonts.monoCaption)
    private let actions = ToolButtonStrip()
    private let pane = IndexImageComparisonPane()
    private let queue = ImageConversionQueue()

    init(owner: ToolPageController, workspace: ImageConverterToolWorkspaceModel) {
        self.workspace = workspace
        quality = IndexSlider("转换质量", range: MediaToolPreferenceKeys.imageConverterQualityRange, step: 0) {
            workspace.quality = $0
            workspace.scheduleConversion(after: workspace.session.items.count > 1 ? .milliseconds(250) : .milliseconds(90))
        }
        fills = NumberConversionOptions(items: [("white", "白色"), ("black", "黑色"), ("custom", "自定义")],
                                        compact: true, accessibilityLabel: "透明区域填充颜色") { key in
            guard let value = ImageTransparencyFillMode(rawValue: key), value != workspace.transparencyFillMode else { return }
            workspace.transparencyFillMode = value
            workspace.convert()
        }
        super.init(owner: owner, empty: "选择图片开始转换", title: "转换设置",
                   replace: "添加要转换的图片", clear: "清除全部转换图片", multiple: true)
        aggregate.setAccessibilityLabel("批量输出摘要")
        inspector.source.append(aggregate, height: 18)
        let add = ToolActionButton("添加图片", symbol: "photo", style: .secondary) { [weak self] in self?.select() }
        let clear = ToolActionButton("清空队列", symbol: IndexActionSymbol.removeResource, style: .secondary) {
            [weak self] in self?.clear()
        }
        add.setActionLabel("添加要转换的图片")
        clear.setActionLabel("清除全部转换图片")
        actions.addSubview(add)
        actions.addSubview(clear)
        inspector.source.append(actions)
        formats.segmentDistribution = .fillEqually
        formats.font = ToolFonts.caption()
        formats.target = self
        formats.action = #selector(formatChanged)
        formats.setAccessibilityLabel("目标格式")
        inspector.settings.label("目标格式")
        inspector.settings.append(formats, height: 28)
        inspector.settings.append(missing, height: 18)
        inspector.settings.append(qualityLabel, height: 18)
        inspector.settings.append(quality, height: 24)
        transparency.label("透明填充")
        transparency.append(fills)
        transparency.append(hex)
        transparency.label("JPEG 和 HEIC 不支持透明区域；请选择转换前用于填充透明像素的颜色。", wraps: true)
        inspector.settings.append(transparency)
        hex.field.setAccessibilityLabel("自定义透明区域填充颜色")
        hex.onEdit = {
            guard workspace.customTransparencyFillHex != $0 else { return }
            workspace.customTransparencyFillHex = $0
            workspace.scheduleConversion(after: .milliseconds(250))
        }
        hex.onSubmit = {
            workspace.normalizeCustomTransparencyFillHex()
            workspace.convert()
        }
        inspector.output.append(facts)
        queue.remove = { id in
            workspace.session.removeItem(id: id)
            workspace.resumePendingConversions()
        }
        workspace.ensureSupportedTargetFormat()
        observe(workspace)
        observe(workspace.session)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc private func formatChanged() {
        guard isLive, targets.indices.contains(formats.selectedSegment) else { return }
        let target = targets[formats.selectedSegment]
        guard target != workspace.targetFormat else { return }
        workspace.targetFormat = target
        workspace.applyDefaultQualityForTarget()
        workspace.convert()
    }

    override func select() {
        guard let owner else { return }
        session.selectImages(filePanel: owner.fileInputPanelClient, allowedContentTypes: ImageWorkflowClient.standardImageContentTypes,
                             onImport: { [workspace] in workspace.convert() })
    }

    override func receive(_ urls: [URL]) {
        session.receiveImageURLs(urls, allowedContentTypes: ImageWorkflowClient.standardImageContentTypes,
                                 onImport: { [workspace] in workspace.convert() })
    }

    override func clear() {
        workspace.pendingConversion.cancel()
        session.reset()
    }

    override func save() {
        guard let owner, session.canSave else { return }
        let count = session.completedCount
        let name = OutputFileNaming.timestampedBase(source: session.singleItem?.filename, fallback: "converted")
        Task { @MainActor [session] in
            let outcome = await session.saveAll(defaultBasename: name, filePanel: owner.fileInputPanelClient,
                                                outputPanel: owner.fileOutputPanelClient)
            ImageSaveOutcomeToasts.presentCountedOutput(outcome, savedCount: count, partialNoun: "张图片", toastCenter: owner.toastCenter)
        }
    }

    override func refresh() {
        let single = session.singleItem
        let count = session.items.count
        let progress = "已完成 \(session.completedCount) / \(count)" + (session.failedCount > 0 ? " · 失败 \(session.failedCount)" : "")
        display(name: single?.filename ?? (count > 0 ? "\(count) 张图片" : nil),
                summary: single.map { ImageOutputPresentation.sourceSummary($0.metadata) } ?? progress,
                format: single?.metadata.format?.displayName ?? workspace.targetFormat.displayName,
                busy: session.isImporting, error: session.error ?? workspace.transparencyError,
                title: single == nil ? "转换队列" : "预览", queue: single == nil)
        formats.isEnabled = isLive && count > 0
        let choices = workspace.outputFormats
        if targets != choices {
            targets = choices
            if !targets.isEmpty { formats.segmentCount = targets.count }
            for (index, choice) in targets.enumerated() { formats.setLabel(choice.displayName, forSegment: index) }
        }
        if !targets.isEmpty { formats.selectedSegment = targets.firstIndex(of: workspace.targetFormat) ?? -1 }
        formats.isHidden = targets.isEmpty
        missing.isHidden = !targets.isEmpty
        formats.setAccessibilityValue(workspace.targetFormat.displayName)
        let showQuality = workspace.canConvert && workspace.targetFormat.supportsLossyQuality
        quality.isHidden = !showQuality
        quality.isLive = showQuality && isLive
        qualityLabel.isHidden = !showQuality
        let percent = "\(Int(workspace.quality * 100))%"
        qualityLabel.display("质量", percent)
        quality.display(workspace.quality, text: percent)
        transparency.isHidden = !workspace.requiresTransparencyFill
        fills.select(workspace.transparencyFillMode.rawValue, reduceMotion: owner?.reduceMotion == true || !isLive)
        fills.setAccessibilityValue(workspace.transparencyFillAccessibilityValue)
        hex.isHidden = workspace.transparencyFillMode != .custom
        hex.setLive(isLive && !transparency.isHidden && !hex.isHidden)
        hex.display(workspace.customTransparencyFillHex)
        hex.field.setAccessibilityValue(workspace.customTransparencyFillAccessibilityValue)
        aggregate.isHidden = single != nil
        actions.isHidden = single != nil
        inspector.output.isHidden = single == nil
        inspector.update(title: workspace.saveButtonTitle, help: session.isSaving ? "正在保存图片" : "保存转换结果",
                         enabled: session.canSave)
        if let single {
            stage.content = pane
            displaySingle(single)
            queue.display([], progress: nil)
        } else {
            stage.content = queue
            displayQueue()
        }
    }

    private func displaySingle(_ item: BatchConversionItem) {
        let bytes = item.metadata.byteCount
        let size = ByteSizeFormatter.format(bytes: bytes)
        let detail: String
        var tone = ToolPalette.textSecondary
        var output: BatchConversionOutput?
        var change: String?
        switch item.state {
        case .idle: detail = "待转换"
        case .converting: detail = "正在转换…"
        case .failed(let message):
            detail = message
            tone = ToolPalette.error
        case .done(let result):
            output = result
            let delta = ImageOutputPresentation.sizeChangeText(sourceBytes: bytes, outputBytes: result.byteCount)
            change = delta
            detail = "输出大小 \(ByteSizeFormatter.format(bytes: result.byteCount)) · \(delta)"
            tone = result.byteCount <= bytes ? ToolPalette.success : ToolPalette.warning
        }
        let metadata = item.metadata
        let value = "\(metadata.pixelWidth)×\(metadata.pixelHeight)，\(metadata.format?.displayName ?? "未知格式")，\(size)"
        pane.display(title: "原图", image: session.sourceImage, label: "待转换的原图", value: value, placeholder: "等待原图预览",
                     busy: item.state == .converting, footer: "原始大小 \(size)", detail: detail, tone: tone,
                     motion: owner?.reduceMotion == true ? .immediate : .animated)
        facts.display(output?.format.displayName, dimensions: output.map { "\($0.pixelWidth)×\($0.pixelHeight)" },
                      quality: output?.quality, change: change ?? "—", tone: tone)
    }

    private func displayQueue() {
        var total = 0, source = 0, output = 0
        for item in session.items {
            total += item.metadata.byteCount
            if case let .done(result) = item.state {
                source += item.metadata.byteCount
                output += result.byteCount
            }
        }
        if source > 0 {
            let change = ImageOutputPresentation.sizeChangeText(sourceBytes: source, outputBytes: output)
            aggregate.stringValue = "\(ByteSizeFormatter.format(bytes: source)) → \(ByteSizeFormatter.format(bytes: output)) · \(change)"
            aggregate.textColor = output <= source ? ToolPalette.success : ToolPalette.warning
        } else {
            aggregate.stringValue = "源 \(ByteSizeFormatter.format(bytes: total))"
            aggregate.textColor = ToolPalette.textSecondary
        }
        aggregate.setAccessibilityValue(aggregate.stringValue)
        let progress = Double(session.completedCount) / Double(max(1, session.items.count))
        queue.display(session.items, progress: session.isProcessing ? progress : nil)
    }
}

private final class ImageConversionQueue: ToolSurface {
    var remove: ((UUID) -> Void)?
    private let scroll = NSScrollView()
    private let column = ImageColumn()
    private let line = ToolSurface()
    private var progress: Double?
    private var rows = [ImageConversionRow]()

    override init(frame: NSRect) {
        super.init(frame: frame)
        fill = ToolPalette.editorBackground
        line.fill = ToolPalette.accent
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = column
        addSubview(scroll)
        addSubview(line)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func display(_ items: [BatchConversionItem], progress: Double?) {
        self.progress = progress
        if rows.map(\.id) != items.map(\.id) {
            column.clearRows()
            rows = items.map { item in
                let id = item.id
                let row = ImageConversionRow(id: id) { [weak self] in self?.remove?(id) }
                column.append(row, height: 60)
                return row
            }
        }
        for (row, item) in zip(rows, items) { row.display(item) }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        // 隐藏的空队列也参与布局，内缩零尺寸会得到原点无穷大的 CGRect.null。
        let viewport = bounds.insetBy(dx: 10, dy: 10)
        scroll.frame = viewport.isNull ? .zero : viewport
        let w = scroll.contentSize.width
        column.frame = CGRect(x: 0, y: 0, width: w, height: column.arrange(w))
        line.frame = CGRect(x: 0, y: 0, width: bounds.width * (progress ?? 0), height: 2)
    }
}

private final class ImageConversionRow: ToolSurface {
    let id: UUID
    private let image = IndexImagePreviewStage()
    private let name = NSTextField.toolLabel("", font: ToolFonts.bodyMedium())
    private let metadata = NSTextField.toolLabel("", font: ToolFonts.caption(), color: ToolPalette.textSecondary)
    private let status = NSTextField.toolLabel("", font: ToolFonts.monoCaption)
    private let delta = NSTextField.toolLabel("", font: ToolFonts.caption())
    private let remove: ToolActionButton
    private let spinner = NSProgressIndicator()
    private var state: ItemConversionState?

    init(id: UUID, onRemove: @escaping () -> Void) {
        self.id = id
        remove = ToolActionButton("移除", symbol: IndexActionSymbol.removeResource, style: .icon, action: onRemove)
        super.init(frame: .zero)
        fill = ToolPalette.panelBackground
        radius = ToolMetrics.CornerRadius.field
        name.lineBreakMode = .byTruncatingMiddle
        status.alignment = .right
        delta.alignment = .right
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.setAccessibilityLabel("正在转换图片")
        [image, name, metadata, status, delta, remove, spinner].forEach { addSubview($0) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func display(_ item: BatchConversionItem) {
        guard state != item.state else { return }
        if state == nil {
            name.stringValue = item.filename
            name.toolTip = item.filename
            metadata.stringValue = ImageOutputPresentation.sourceSummary(item.metadata)
            image.display(item.thumbnail, label: "待转换的原图", value: item.filename, placeholder: "", motion: .immediate)
            remove.setActionLabel("移除 \(item.filename)")
        }
        state = item.state
        spinner.isHidden = item.state != .converting
        if spinner.isHidden { spinner.stopAnimation(nil) } else { spinner.startAnimation(nil) }
        status.textColor = ToolPalette.textPrimary
        delta.stringValue = ""
        switch item.state {
        case .idle: status.stringValue = "待转换"
        case .converting: status.stringValue = "转换中…"
        case .failed(let error):
            status.stringValue = error
            status.textColor = ToolPalette.error
        case .done(let output):
            status.stringValue = "\(output.format.displayName) · \(ByteSizeFormatter.format(bytes: output.byteCount))"
            delta.stringValue = ImageOutputPresentation.sizeChangeText(sourceBytes: item.metadata.byteCount, outputBytes: output.byteCount)
            delta.textColor = output.byteCount <= item.metadata.byteCount ? ToolPalette.success : ToolPalette.warning
        }
        status.toolTip = status.stringValue
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        image.frame = CGRect(x: 10, y: 8, width: 44, height: 44)
        name.frame = CGRect(x: 64, y: 12, width: max(0, w - 240), height: 18)
        metadata.frame = CGRect(x: 64, y: 32, width: max(0, w - 240), height: 16)
        status.frame = CGRect(x: w - 170, y: delta.stringValue.isEmpty ? 21 : 12, width: 126, height: 18)
        delta.frame = CGRect(x: w - 170, y: 32, width: 126, height: 16)
        spinner.frame = CGRect(x: w - 115, y: 22, width: 16, height: 16)
        remove.frame = CGRect(x: w - 34, y: 18, width: 24, height: 24)
    }
}
