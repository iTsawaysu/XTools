import XToolsCore
import AppKit
import Combine

@MainActor
final class ImageCompressorToolWorkspaceModel: ObservableObject {
    static let key = ToolWorkspaceKey<ImageCompressorToolWorkspaceModel>(toolID: ImageHubWorkspaceModel.toolID, slot: "compressor") { preferences in
        ImageCompressorToolWorkspaceModel(preferences: preferences)
    }

    let session = ImageProcessedOutputSession()

    @Published var compressionPreference: ImageCompressionPreference {
        didSet {
            preferences.set(compressionPreference, for: MediaToolPreferenceKeys.imageCompressorPreference)
            if oldValue != compressionPreference { renderIfLoaded() }
        }
    }
    @Published var limitsDimensions: Bool {
        didSet {
            preferences.set(limitsDimensions, for: MediaToolPreferenceKeys.imageCompressorLimitsDimensions)
            if oldValue != limitsDimensions { renderIfLoaded() }
        }
    }
    @Published var maxPixelLength: Int {
        didSet {
            preferences.set(maxPixelLength, for: MediaToolPreferenceKeys.imageCompressorMaxPixelLength)
            if limitsDimensions, oldValue != maxPixelLength { renderIfLoaded() }
        }
    }

    private let preferences: ToolPreferenceStore

    init(preferences: ToolPreferenceStore) {
        self.preferences = preferences
        compressionPreference = preferences.value(for: MediaToolPreferenceKeys.imageCompressorPreference)
        limitsDimensions = preferences.value(for: MediaToolPreferenceKeys.imageCompressorLimitsDimensions)
        maxPixelLength = preferences.value(for: MediaToolPreferenceKeys.imageCompressorMaxPixelLength)
    }

}

private extension ImageCompressorToolWorkspaceModel {
    // 配置生效时同步使旧输出失效。尚在导入的文件会在读取结束后取得最新配置。
    func renderIfLoaded() {
        guard session.source != nil else { return }
        session.renderInBackground(operation: .compression, compressorRenderer())
    }

    func compressorRenderer() -> ImageBackgroundOutputRenderer {
        let preference = compressionPreference
        let dimensionLimit = limitsDimensions ? maxPixelLength : nil
        let optimizer = AppImageOptimizer.make()

        return { selection in
            try ImageProcessor.compress(
                data: selection.data,
                sourceFilenameExtension: selection.filenameExtension,
                quality: preference.qualityUpperBound,
                minimumQuality: preference.qualityLowerBound,
                maxPixelLength: dimensionLimit,
                optimizer: optimizer
            )
        }
    }
}

final class ImageCompressorContent: ImageProcessedContent {
    private let workspace: ImageCompressorToolWorkspaceModel
    private let comparison = ImageComparison()
    private let preference: NumberConversionOptions
    private let limit: ToolOptionSwitch
    private let pixels: ToolNumberInput
    private let sizeRow = ToolSurface()

    init(owner: ToolPageController, workspace: ImageCompressorToolWorkspaceModel) {
        self.workspace = workspace
        preference = NumberConversionOptions(items: ImageCompressionPreference.allCases.map { ($0.rawValue, $0.displayName) },
                                             compact: true, accessibilityLabel: "优化偏好") { key in
            guard let value = ImageCompressionPreference(rawValue: key), value != workspace.compressionPreference else { return }
            workspace.compressionPreference = value
        }
        limit = ToolOptionSwitch(title: "限制尺寸", isOn: workspace.limitsDimensions) { workspace.limitsDimensions = $0 }
        pixels = ToolNumberInput(value: workspace.maxPixelLength, range: MediaToolPreferenceKeys.imageCompressorMaxPixelLengthRange,
                                 fieldWidth: 62) { workspace.maxPixelLength = $0 }
        super.init(owner: owner, session: workspace.session, workflow: .compression, operation: .compression, basename: "compressed",
                   empty: "选择图片开始优化", title: "压缩设置", replace: "更换要优化的图片", clear: "清除当前优化图片",
                   renderer: workspace.compressorRenderer)
        inspector.settings.label("优化偏好")
        inspector.settings.append(preference)
        inspector.settings.append(limit)
        pixels.field.setAccessibilityLabel("输出最大像素边长")
        let title = NSTextField.toolLabel("输出尺寸不超过", font: ToolFonts.body, color: ToolPalette.textSecondary)
        let units = NSTextField.toolLabel("px", font: ToolFonts.caption(), color: ToolPalette.textSecondary)
        title.frame = CGRect(x: 0, y: 5, width: 92, height: 18)
        pixels.frame = CGRect(x: 98, y: 0, width: 62, height: 28)
        units.frame = CGRect(x: 166, y: 6, width: 22, height: 16)
        [title, pixels, units].forEach { sizeRow.addSubview($0) }
        inspector.settings.append(sizeRow, height: 28)
        inspector.output.append(comparison.facts)
        stage.content = comparison
        observe(workspace)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func save() {
        if let editor = pixels.field.currentEditor() as? NSTextView {
            guard !editor.hasMarkedText(), window?.makeFirstResponder(nil) == true else { return }
        }
        guard session.assessment(for: .compression)?.canSave == true else { return }
        super.save()
    }

    override func refresh() {
        super.refresh()
        preference.select(workspace.compressionPreference.rawValue, reduceMotion: owner?.reduceMotion == true || !isLive)
        limit.display(workspace.limitsDimensions)
        limit.setLive(isLive && session.source != nil)
        pixels.display(workspace.maxPixelLength)
        pixels.setLive(isLive && workspace.limitsDimensions && session.source != nil)
        sizeRow.isHidden = !workspace.limitsDimensions
        let assessment = session.assessment(for: .compression)
        comparison.display(session, assessment: assessment, compressing: true, reduceMotion: owner?.reduceMotion == true)
        let blocked = assessment?.canSave == false && !session.isProcessing
        inspector.update(title: "保存优化图片", help: session.isSaving ? "正在保存图片" : "保存优化图片",
                         enabled: assessment?.canSave == true && !session.isProcessing && !session.isSaving,
                         note: blocked ? "未生成更小文件，试试「更小体积」或限制尺寸。" : nil)
    }
}
