import Foundation
import XToolsCore

@MainActor
enum IndexBase64StringSegment {
    static var configuration: IndexConverterPage {
        IndexConverterPage(
            segment: .base64,
            modes: [
                IndexConverterMode(id: "enc", label: "编码"),
                IndexConverterMode(id: "dec", label: "解码")
            ],
            initialMode: "dec",
            placeholder: "在此粘贴文本或 Base64…",
            backfillsOutputOnModeChange: true,
            // 编码方向空格是有效字符（严格空判定）；解码方向纯空白视为
            // 空态，否则用户清空内容残留空白时会看到「不是有效的 Base64」。
            isEmptyInputForMode: { input, mode in
                mode == "enc"
                    ? input.isEmpty
                    : input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            },
            errorMessage: { error in
                (error as? Base64Conversion.ConversionError)?.errorDescription
                    ?? "Base64 解码失败。"
            }
        ) { input, mode in
            mode == "enc" ? Base64Conversion.encode(input) : try Base64Conversion.decode(input)
        }
    }
}
