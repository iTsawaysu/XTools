import Foundation
import XToolsCore

@MainActor
enum IndexUnicodeSegment {
    static var configuration: IndexConverterPage {
        IndexConverterPage(
            segment: .unicode,
            modes: [
                IndexConverterMode(id: "enc", label: "文本→Unicode"),
                IndexConverterMode(id: "dec", label: "Unicode→文本")
            ],
            placeholder: "输入文本或 \\u 转义…",
            backfillsOutputOnModeChange: true,
            errorMessage: { error in
                (error as? UnicodeEscaping.DecodingError)?.errorDescription
                    ?? "Unicode 转义解码失败。"
            }
        ) { input, mode in
            if mode == "enc" {
                return UnicodeEscaping.encode(input)
            }
            return try UnicodeEscaping.decodeValidated(input)
        }
    }
}
