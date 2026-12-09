import XToolsCore
import SwiftUI

enum ImageOutputPresentation {
    static func sourceSummary(_ metadata: ImageMetadata) -> String {
        "\(metadata.pixelWidth)×\(metadata.pixelHeight) · \(metadata.format?.displayName ?? "未知格式") · \(ByteSizeFormatter.format(bytes: metadata.byteCount))"
    }

    static func sizeChangeText(_ assessment: ImageOutputAssessment) -> String {
        sizeChangeText(percent: assessment.sizeDeltaPercent)
    }

    /// 字节数直接比较的同一套措辞（批量行与检查器聚合行共用）。
    static func sizeChangeText(sourceBytes: Int, outputBytes: Int) -> String {
        guard sourceBytes > 0 else { return "—" }
        let percent = Int(((Double(outputBytes) - Double(sourceBytes)) / Double(sourceBytes) * 100).rounded())
        return sizeChangeText(percent: percent)
    }

    private static func sizeChangeText(percent: Int) -> String {
        if percent < 0 {
            return "减少 \(abs(percent))%"
        }
        if percent > 0 {
            return "增大 \(percent)%"
        }
        return "无变化"
    }

    static func outputSummary(_ assessment: ImageOutputAssessment, includeQuality: Bool = true) -> String {
        var parts = [
            assessment.output.format.displayName,
            ByteSizeFormatter.format(bytes: assessment.output.byteCount),
            sizeChangeText(assessment)
        ]
        if includeQuality, let quality = assessment.output.quality {
            parts.append("实际质量 \(Int(quality * 100))%")
        }
        return parts.joined(separator: " · ")
    }

    static func processingOutputSummary(_ assessment: ImageOutputAssessment) -> String {
        outputSummary(assessment, includeQuality: false)
    }

    static func compressionStatus(_ assessment: ImageOutputAssessment) -> String {
        guard assessment.canSave else {
            return blockedCompressionMessage
        }

        let output = assessment.output
        let size = "\(output.pixelWidth)×\(output.pixelHeight)"
        let qualityText = output.quality.map { "，实际质量 \(Int($0 * 100))%" } ?? ""
        return "可保存，输出 \(output.format.displayName)，尺寸 \(size)\(qualityText)"
    }

    static var blockedCompressionMessage: String {
        "未生成更小文件"
    }

    /// 输出大于原图时的保存按钮词表：图片工作流页共用同一确认措辞，
    /// 避免「仍然保存更大的文件」在各页各写一份。水印页按契约固定用
    /// 简短「保存」，不接此词表。
    static func saveTitle(requiresExplicitLargerSave: Bool, fallback: String) -> String {
        requiresExplicitLargerSave ? "仍然保存更大的文件" : fallback
    }

    static func color(for assessment: ImageOutputAssessment) -> Color {
        switch assessment.severity {
        case .success:
            return ToolTheme.success
        case .warning, .blocked:
            return ToolTheme.warning
        }
    }
}

struct ImagePreviewSize: View {
    let label: LocalizedStringKey
    let text: String
    let tone: Color

    var body: some View {
        HStack(spacing: ToolMetrics.Spacing.sm) {
            Text(label)
                .font(ToolTypography.caption)
                .foregroundStyle(ToolTheme.textSecondary)
            Spacer(minLength: 8)
            Text(text)
                .font(ToolTypography.monoLabel)
                .foregroundStyle(tone)
                .toolNumericTransition(value: text)
        }
        .accessibilityElement(children: .combine)
    }
}
