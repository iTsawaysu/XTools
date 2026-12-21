import Foundation

enum YAMLProcessingPreflight {
    static let maximumDepth = 64
    static let maximumKeyNodes = 1_000_000
    @TaskLocal static var maximumKeyBytes = StructuredTextExecution.maximumOutputBytes

    struct Summary {
        var hasAliases = false
        var hasAnchors = false
        var outputUpperBound = 0
    }

    static func inspect(_ input: String, indent: Int = 2, constructsValues: Bool = false) throws -> Summary {
        try StructuredTextExecution.validateInput(input, format: "YAML")
        try StructuredTextExecution.checkCancellation()

        var summary = Summary()
        summary.outputUpperBound = input.utf8.count
        guard !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return summary
        }

        let res = RustCoreBridge.yamlValidateData(
            input,
            checkExpansion: constructsValues,
            maxKeyBytes: maximumKeyBytes,
            maxOutputBytes: StructuredTextExecution.outputByteLimit,
            indent: indent
        )
        if res.code == -1 {
            throw CancellationError()
        }
        if res.code == 4 {
            let reason = String(decoding: res.data, as: UTF8.self)
            throw StructuredTextResourceError(
                format: "YAML",
                reason: reason.isEmpty ? "嵌套或别名引用深度超过 64 层处理上限" : reason
            )
        }
        if res.code == 0, res.data.count >= 2 {
            summary.hasAnchors = res.data[0] != 0
            summary.hasAliases = res.data[1] != 0
        }
        try StructuredTextExecution.checkCancellation()
        return summary
    }
}
