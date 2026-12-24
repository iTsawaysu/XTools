import AppKit
import XToolsCore

final class ImageGrayscaleContent: ImageProcessedContent {
    private let comparison = ImageComparison()

    init(owner: ToolPageController, session: ImageProcessedOutputSession) {
        super.init(owner: owner, session: session, workflow: .grayscale, operation: .grayscale, basename: "grayscale",
                   empty: "选择图片开始生成灰度图", title: "灰度设置", replace: "更换要生成灰度图的图片", clear: "清除当前灰阶图片",
                   renderer: { { selection in
                       try ImageProcessor.grayscale(data: selection.data, sourceFilenameExtension: selection.filenameExtension,
                                                    outputFormat: nil, quality: ImageProcessor.highFidelityEncodingQuality)
                   } })
        inspector.settings.label("灰度图保留原尺寸与格式，不做额外压缩。", wraps: true)
        inspector.output.append(comparison.facts)
        stage.content = comparison
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func refresh() {
        super.refresh()
        let assessment = session.assessment(for: .grayscale)
        comparison.display(session, assessment: assessment, compressing: false, reduceMotion: owner?.reduceMotion == true)
        let title = ImageOutputPresentation.saveTitle(requiresExplicitLargerSave: assessment?.requiresExplicitLargerSave == true,
                                                      fallback: "保存")
        inspector.update(title: title, help: session.isSaving ? "正在保存图片" : "保存灰度图",
                         enabled: session.output != nil && !session.isProcessing && !session.isSaving)
    }
}

/// 灰度和压缩共用双栏画布。压缩策略阻止保存时隐藏输出图、质量和体积信息。
final class ImageComparison: ToolSurface {
    private let before = IndexImageComparisonPane()
    private let after = IndexImageComparisonPane()
    let facts = ImageOutputFacts()

    override init(frame: NSRect) {
        super.init(frame: frame)
        fill = .clear
        addSubview(before)
        addSubview(after)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let gap = ToolMetrics.Spacing.sm
        let width = max(0, (bounds.width - gap) / 2)
        before.frame = CGRect(x: 0, y: 0, width: width, height: bounds.height)
        after.frame = CGRect(x: width + gap, y: 0, width: width, height: bounds.height)
    }

    func display(_ session: ImageProcessedOutputSession, assessment: ImageOutputAssessment?,
                 compressing: Bool, reduceMotion: Bool) {
        let sourceBytes = session.sourceMetadata.map { ByteSizeFormatter.format(bytes: $0.byteCount) } ?? "—"
        let blocked = compressing && assessment?.canSave == false
        let result = blocked ? nil : assessment
        let bytes = result.map { ByteSizeFormatter.format(bytes: $0.output.byteCount) } ?? "—"
        let delta = result.map { ImageOutputPresentation.sizeChangeText($0) }
        let tone: NSColor = result.map {
            compressing ? ImageOutputPresentation.color(for: $0)
                : $0.requiresExplicitLargerSave ? ToolPalette.warning : ToolPalette.textPrimary
        } ?? ToolPalette.textTertiary
        let placeholder = compressing
            ? (blocked ? ImageOutputPresentation.blockedCompressionMessage : "选择图片后显示优化结果") : "等待灰度图结果"
        let value: String
        if session.isProcessing {
            value = compressing ? "正在优化图片" : "正在生成灰度图"
        } else if let result {
            value = compressing ? "输出大小 \(bytes)，\(ImageOutputPresentation.compressionStatus(result))"
                : ImageOutputPresentation.processingOutputSummary(result)
        } else {
            value = placeholder
        }
        let motion: IndexImagePreviewReplacementMotion = reduceMotion ? .immediate : .animated
        before.display(title: "原图", image: session.sourceImage, label: compressing ? "图片优化原图预览" : "灰阶转换原图预览",
                       value: "原始大小 \(sourceBytes)", placeholder: "等待原图预览", footer: "原始大小", detail: sourceBytes, motion: motion)
        after.display(title: compressing ? "优化结果" : "灰度图", image: blocked ? nil : session.outputImage,
                      label: compressing ? "图片优化结果预览" : "灰阶转换结果预览", value: value, placeholder: placeholder,
                      busy: session.isProcessing, badge: compressing ? delta : nil, footer: "输出大小",
                      detail: bytes, tone: tone, motion: motion)
        let deltaTone = result.map { $0.sizeDeltaPercent <= 0 ? ToolPalette.success : ToolPalette.warning }
        facts.display(result?.output.format.displayName, dimensions: result.map { "\($0.output.pixelWidth)×\($0.output.pixelHeight)" },
                      quality: compressing ? result?.output.quality : nil, change: compressing ? nil : (delta ?? "—"),
                      tone: deltaTone ?? ToolPalette.textTertiary)
    }
}
