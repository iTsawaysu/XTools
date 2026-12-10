import Foundation
import XToolsCore

@MainActor
enum IndexURLCoderSegment {
    static var configuration: IndexConverterPage {
        IndexConverterPage(
            segment: .url,
            modes: [
                IndexConverterMode(id: "enc", label: "编码"),
                IndexConverterMode(id: "dec", label: "解码")
            ],
            placeholder: "输入路径片段或查询参数值",
            backfillsOutputOnModeChange: true,
            errorMessage: { error in
                (error as? URLPercentCoding.CodingError)?.errorDescription
                    ?? "URL 解码失败。"
            }
        ) { input, mode in
            if mode == "enc" {
                return URLPercentCoding.encodeComponent(input)
            }

            return try URLPercentCoding.decode(input)
        }
    }
}
